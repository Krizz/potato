const $ = (id) => document.getElementById(id);
const encoder = new TextEncoder();
const decoder = new TextDecoder();
let socket;
let retry = 1000;
let macOnline = false;
let running = false;

function secret() {
  // The key arrives in the fragment, which browsers never send to the server. It stays in the URL so
  // Add to Home Screen keeps it; the Home Screen app has its own storage, separate from Safari's.
  const fromLink = location.hash.slice(1);
  try {
    if (fromLink) localStorage.setItem("pairing", fromLink);
    return fromLink || localStorage.getItem("pairing") || "";
  } catch {
    return fromLink;
  }
}

async function pairing() {
  let raw;
  try {
    raw = Uint8Array.from(atob(secret().replace(/-/g, "+").replace(/_/g, "/")), (c) => c.charCodeAt(0));
  } catch {
    return null;
  }
  if (raw.length !== 32) return null;
  const key = await crypto.subtle.importKey("raw", raw, "AES-GCM", false, ["encrypt", "decrypt"]);
  const digest = await crypto.subtle.digest("SHA-256", new Uint8Array([...raw, ...encoder.encode("room")]));
  const room = Array.from(new Uint8Array(digest).slice(0, 16), (b) => b.toString(16).padStart(2, "0")).join("");
  return { key, room };
}

async function seal(key, message) {
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const body = await crypto.subtle.encrypt({ name: "AES-GCM", iv }, key, encoder.encode(JSON.stringify(message)));
  const frame = new Uint8Array(12 + body.byteLength);
  frame.set(iv);
  frame.set(new Uint8Array(body), 12);
  return frame;
}

async function unseal(key, frame) {
  const bytes = new Uint8Array(frame);
  const plain = await crypto.subtle.decrypt({ name: "AES-GCM", iv: bytes.slice(0, 12) }, key, bytes.slice(12));
  return JSON.parse(decoder.decode(plain));
}

function setPresence(online, text) {
  macOnline = online;
  $("presence").textContent = text ?? (online ? "Mac online" : "Mac offline");
  $("presence").classList.toggle("online", online);
  $("send").disabled = !online;
  $("stop").disabled = !online;
}

function render(state) {
  running = state.running;
  $("status").textContent = state.status;
  $("question").hidden = !state.question;
  $("question").textContent = state.question ?? "";
  $("options").replaceChildren(
    ...(state.options ?? []).map((option) => {
      const button = document.createElement("button");
      button.type = "button";
      button.textContent = option;
      button.onclick = () => run(option);
      return button;
    }),
  );
  $("stop").hidden = !running;
  $("send").textContent = state.question ? "Answer" : "Send";
}

async function start() {
  const paired = await pairing();
  if (!paired) {
    $("presence").hidden = true;
    $("unpaired").hidden = false;
    return;
  }
  $("remote").hidden = false;
  const { key, room } = paired;

  const send = async (tool, task) => {
    if (!macOnline || socket?.readyState !== WebSocket.OPEN) return false;
    const message = { from: "phone", t: Date.now(), id: crypto.randomUUID(), tool };
    if (task) message.task = task;
    socket.send(await seal(key, message));
    return true;
  };

  window.run = async (task) => {
    if (await send("run_task", task)) $("reply").textContent = "Sent.";
    return macOnline;
  };

  const connect = () => {
    if (socket && socket.readyState <= WebSocket.OPEN) return;
    setPresence(false, "Connecting…");
    socket = new WebSocket(`${location.protocol === "https:" ? "wss" : "ws"}://${location.host}/ws/${room}?role=phone`);
    socket.binaryType = "arraybuffer";
    socket.onopen = () => (retry = 1000);
    socket.onmessage = async ({ data }) => {
      if (typeof data === "string") return setPresence(JSON.parse(data).mac === true);
      let message;
      try {
        message = await unseal(key, data);
      } catch {
        return;
      }
      if (message.from !== "mac" || Math.abs(Date.now() - message.t) > 120_000) return;
      if (typeof message.reply === "string") $("reply").textContent = message.reply;
      if (typeof message.status === "string") render(message);
    };
    socket.onclose = () => {
      setPresence(false, "Reconnecting…");
      if (document.visibilityState === "visible") setTimeout(connect, retry);
      retry = Math.min(retry * 2, 15_000);
    };
  };

  $("form").onsubmit = async (event) => {
    event.preventDefault();
    const task = $("task").value.trim();
    if (task && (await window.run(task))) $("task").value = "";
  };
  $("task").onkeydown = (event) => {
    if (event.key === "Enter" && !event.shiftKey && !event.isComposing) {
      event.preventDefault();
      $("form").requestSubmit();
    }
  };
  $("stop").onclick = () => send("stop_task");
  // iOS drops sockets of backgrounded pages; reconnect as soon as the page is visible again.
  document.addEventListener("visibilitychange", () => document.visibilityState === "visible" && connect());
  connect();
}

start();
