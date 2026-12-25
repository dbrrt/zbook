// Compares every page of a static site, which the native program wrote, with what the same address gives
// when WebAssembly answers it. Usage: node wasm.mjs <site>
import { readFileSync, readdirSync } from "node:fs";
import { join } from "node:path";

const site = process.argv[2];
const files = readdirSync(join(site, "_zbook"));
const read = (pattern) => readFileSync(join(site, "_zbook", files.find((name) => pattern.test(name))));
const { instance } = await WebAssembly.instantiate(read(/^stories-.*\.wasm$/), {});
const { memory, allocate, load, respond } = instance.exports;
const put = (bytes) => {
  const at = allocate(bytes.length);
  new Uint8Array(memory.buffer).set(bytes, at);
  return at;
};
const book = read(/^book-/);
if (!load(put(book), book.length)) throw new Error("the index was refused");
const ask = (address) => {
  const bytes = new TextEncoder().encode(address);
  const packed = respond(put(bytes), bytes.length, 0);
  return JSON.parse(new TextDecoder().decode(new Uint8Array(memory.buffer, Number(packed & 0xffffffffn), Number(packed >> 32n))));
};

let compared = 0;
for (const kind of ["preview", "html", "story", "docs"]) {
  for (const id of readdirSync(join(site, kind))) {
    const native = readFileSync(join(site, kind, id, "index.html"), "utf8");
    if (ask(`/${kind}/${id}/`).body !== native) {
      console.error(`${kind}/${id} differs`);
      process.exitCode = 1;
    }
    compared++;
  }
}
// Arguments reach the story, and what comes back is the shortest address.
const story = ask("/preview/forms-button--primary/?arg.label=%3CGo%3E");
if (!story.body.includes("&lt;Go&gt;</button>")) throw new Error("the argument was not used");
const short = ask("/story/forms-button--primary/?arg.label=Go&arg.disabled=false&global.theme=light");
if (short.location !== "../../story/forms-button--primary/?arg.label=Go") throw new Error(`redirected to ${short.location}`);
console.log(`${compared} pages are the same from WebAssembly and from the native program`);
