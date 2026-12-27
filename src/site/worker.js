// Answers addresses that a static host cannot: those that change a story, and searches. The pages come
// from the same code as on the server, compiled to WebAssembly.
const wasm = "@WASM@";
const book = "@BOOK@";
const root = new URL("./", location.href);

let module;
let instance;
const start = async () => {
  module ??= Promise.all([
    WebAssembly.compileStreaming(fetch(new URL(wasm, root))),
    fetch(new URL(book, root)).then((response) => response.arrayBuffer()),
  ]);
  const [compiled, index] = await module;
  const fresh = await WebAssembly.instantiate(compiled, {});
  if (!fresh.exports.load(put(fresh, new Uint8Array(index)), index.byteLength)) throw new Error("the index does not fit the stories");
  return fresh;
};
const put = ({ exports }, bytes) => {
  const at = exports.allocate(bytes.length);
  new Uint8Array(exports.memory.buffer).set(bytes, at);
  return at;
};
const text = ({ exports }, packed) =>
  new TextDecoder().decode(new Uint8Array(exports.memory.buffer, Number(packed & 0xffffffffn), Number(packed >> 32n)));

const ask = async (address, problem = "") => {
  instance ??= start().catch((error) => { instance = module = undefined; throw error; });
  const running = await instance;
  const [bytes, extra] = [address + problem, problem].map((part) => new TextEncoder().encode(part));
  try {
    return JSON.parse(text(running, running.exports.respond(put(running, bytes), bytes.length, extra.length)));
  } catch (error) {
    if (!(error instanceof WebAssembly.RuntimeError) || problem) throw error;
    const message = text(running, running.exports.panicMessage()) || String(error.message);
    instance = undefined; // A stopped module may have left anything behind.
    return ask(address, message);
  }
};

addEventListener("install", () => skipWaiting());
addEventListener("activate", (event) => event.waitUntil(clients.claim()));
addEventListener("fetch", (event) => {
  const url = new URL(event.request.url);
  if (event.request.method !== "GET" || !url.search || !url.href.startsWith(root.href)) return;
  const path = "/" + url.href.slice(root.href.length, -url.search.length).replace(/#.*/, "");
  if (!/^\/(story|grid|preview|html|docs|page|search|components)(\/|$)/.test(path)) return;
  event.respondWith((async () => {
    const reply = await ask(path + url.search);
    if (reply.location) return Response.redirect(new URL(reply.location, url), 302);
    return new Response(reply.body, { status: reply.status, headers: { "content-type": reply.type } });
  })());
});
