// Service worker so o suficiente para o app poder ser instalado no celular.
// De proposito NAO guarda copia das telas: painel com dado velho e pior que
// painel que demora meio segundo a mais.
self.addEventListener("install", () => self.skipWaiting());
self.addEventListener("activate", e => e.waitUntil(self.clients.claim()));

// Aviso de manutencao: vem da funcao avisar, chamada pelo agendamento diario do banco.
self.addEventListener("push", e => {
  let aviso = { titulo: "Julia Avila Beauty", corpo: "Você tem uma novidade." };
  try { aviso = { ...aviso, ...e.data.json() }; } catch (err) {}
  e.waitUntil(
    self.registration.showNotification(aviso.titulo, {
      body: aviso.corpo,
      icon: "icon-192.png",
      badge: "icon-192.png",
      tag: aviso.tag || "geral",
      data: { url: aviso.url || "/" }
    })
  );
});

// Tocar na notificacao: se o app ja esta aberto, leva ele pra lista em vez de
// abrir uma segunda copia por cima.
self.addEventListener("notificationclick", e => {
  e.notification.close();
  const url = e.notification.data?.url || "/";
  e.waitUntil((async () => {
    const abertas = await clients.matchAll({ type: "window", includeUncontrolled: true });
    for (const janela of abertas) {
      try { await janela.navigate(url); return janela.focus(); } catch (err) {}
    }
    return clients.openWindow(url);
  })());
});
