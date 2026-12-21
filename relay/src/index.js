import { DurableObject } from "cloudflare:workers";

const MAX_FRAME = 1 << 20;
const MAX_PHONES = 4;

export default {
  fetch(request, env) {
    const room = new URL(request.url).pathname.match(/^\/ws\/([0-9a-f]{32})$/)?.[1];
    if (!room) return new Response("Not found", { status: 404 });
    if (request.headers.get("Upgrade") !== "websocket") return new Response("Expected a WebSocket", { status: 426 });
    return env.ROOMS.get(env.ROOMS.idFromName(room)).fetch(request);
  },
};

// Only forwards frames between the Mac and its phones; they are sealed with a key the relay never receives.
export class Room extends DurableObject {
  fetch(request) {
    const role = new URL(request.url).searchParams.get("role");
    if (role !== "mac" && role !== "phone") return new Response("Unknown role", { status: 400 });
    const existing = this.open(role);
    const stale = role === "mac" ? existing : existing.slice(0, Math.max(0, existing.length - MAX_PHONES + 1));
    for (const socket of stale) socket.close(4000, "Replaced");
    const { 0: client, 1: server } = new WebSocketPair();
    this.ctx.acceptWebSocket(server, [role]);
    this.announce();
    return new Response(null, { status: 101, webSocket: client });
  }

  webSocketMessage(socket, message) {
    if (typeof message === "string" || message.byteLength > MAX_FRAME) return;
    const target = this.ctx.getTags(socket)[0] === "mac" ? "phone" : "mac";
    for (const peer of this.open(target)) peer.send(message);
  }

  webSocketClose(socket) {
    this.closed(socket);
  }

  webSocketError(socket) {
    this.closed(socket);
  }

  closed(socket) {
    try {
      socket.close();
    } catch {}
    this.announce();
  }

  open(role) {
    return this.ctx.getWebSockets(role).filter((socket) => socket.readyState === WebSocket.OPEN);
  }

  announce() {
    const macs = this.open("mac");
    const phones = this.open("phone");
    for (const mac of macs) mac.send(JSON.stringify({ phones: phones.length }));
    for (const phone of phones) phone.send(JSON.stringify({ mac: macs.length > 0 }));
  }
}
