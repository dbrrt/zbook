// The renderer for stories written in JavaScript or TypeScript. `zbook` copies it into a project and starts it
// with Node or Bun. See docs/protocol.md.
//
//   adapter.mjs build <directory> <mode> [hot]   Bundles the stories into <directory>
//   adapter.mjs serve <directory>                Answers zbook over standard input and output
//   adapter.mjs migrate                          Writes zbook.json for a Storybook project
import { createHash } from "node:crypto";
import { existsSync, mkdirSync, readFileSync, readdirSync, writeFileSync, writeSync } from "node:fs";
import { createRequire } from "node:module";
import { dirname, join, relative, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { applyArgs, contextOf, describeArgs, globalsOf, idOf, load, projectOf, storiesOf, titleOf } from "./csf.js";

const version = 4;
const here = dirname(fileURLToPath(import.meta.url));
const root = process.cwd();
const frameworks = { html: [], react: ["react", "react-dom"], vue: ["vue"], svelte: ["svelte"] };

class Mistake extends Error {}

const readSettings = () => {
  let settings;
  try {
    settings = JSON.parse(readFileSync("zbook.json", "utf8"));
  } catch (error) {
    throw new Mistake(`zbook.json: ${error.message}`);
  }
  const known = ["stories", "project", "framework", "runtime", "server", "assets", "public", "brand", "head"];
  for (const name of Object.keys(settings)) if (!known.includes(name)) throw new Mistake(`zbook.json: there is no setting "${name}". Known are: ${known.join(", ")}`);
  if (!settings.framework) {
    const { dependencies, devDependencies, peerDependencies } = existsSync("package.json") ? JSON.parse(readFileSync("package.json", "utf8")) : {};
    const used = { ...peerDependencies, ...devDependencies, ...dependencies };
    settings.framework = ["react", "vue", "svelte"].find((name) => used[name]) ?? "html";
  }
  if (!Object.hasOwn(frameworks, settings.framework)) throw new Mistake(`zbook.json: there is no framework "${settings.framework}". Known are: ${Object.keys(frameworks).join(", ")}`);
  settings.stories = [settings.stories ?? "src"].flat();
  return settings;
};

/** Every file below `directory`, in an order that is the same on every machine. */
const walk = (directory) =>
  readdirSync(directory, { withFileTypes: true })
    .sort((a, b) => (a.name < b.name ? -1 : 1))
    .flatMap((entry) => (entry.name.startsWith(".") || entry.name === "node_modules" ? [] : entry.isDirectory() ? walk(join(directory, entry.name)) : [join(directory, entry.name)]));

const find = (settings) => {
  const stories = [];
  const pages = [];
  for (const directory of settings.stories) {
    if (!existsSync(directory)) throw new Mistake(`zbook.json: there is no directory "${directory}"`);
    for (const path of walk(directory)) {
      if (/\.stories\.[cm]?[jt]sx?$/.test(path)) stories.push({ path, inside: relative(directory, path) });
      else if (path.endsWith(".md")) pages.push(path);
    }
  }
  if (!stories.length) throw new Mistake(`There are no stories in "${settings.stories.join('", "')}". Add a file such as ${join(settings.stories[0], "button.stories.js")}`);
  return { stories, pages };
};

/** Requires what the project has installed, also when only another tool brought it along. */
const borrow = (name) => {
  let from = createRequire(join(root, "package.json"));
  try {
    return from(name);
  } catch (error) {
    if (error.code !== "MODULE_NOT_FOUND") throw error;
  }
  for (const tool of ["vite", "storybook", "tsup", "@storybook/builder-vite"]) {
    try {
      return createRequire(from.resolve(tool))(name);
    } catch {}
  }
};

/** Turns Svelte and Vue components into JavaScript. Works in both bundlers. */
const components = (side, mode) => ({
  name: "zbook-components",
  setup(build) {
    const styles = new Map();
    build.onLoad({ filter: /\.svelte$/ }, async ({ path }) => {
      const { compile } = borrow("svelte/compiler");
      const { js } = compile(readFileSync(path, "utf8"), { filename: relative(root, path), generate: side, dev: mode === "development", css: "injected" });
      return { contents: js.code, loader: "js", resolveDir: dirname(path) };
    });
    build.onLoad({ filter: /\.svelte\.[jt]s$/ }, async ({ path }) => {
      const { compileModule } = borrow("svelte/compiler");
      let source = readFileSync(path, "utf8");
      if (path.endsWith("ts")) source = globalThis.Bun ? new Bun.Transpiler({ loader: "ts" }).transformSync(source) : borrow("esbuild").transformSync(source, { loader: "ts" }).code;
      return { contents: compileModule(source, { filename: relative(root, path), generate: side, dev: mode === "development" }).js.code, loader: "js", resolveDir: dirname(path) };
    });
    build.onResolve({ filter: /\.vue\?style=\d+$/ }, ({ path }) => ({ path, namespace: "zbook-style" }));
    build.onLoad({ filter: /.*/, namespace: "zbook-style" }, ({ path }) => ({ contents: styles.get(path), loader: "css", resolveDir: dirname(path) }));
    build.onLoad({ filter: /\.vue$/ }, async ({ path }) => {
      const sfc = borrow("vue/compiler-sfc");
      const { descriptor, errors } = sfc.parse(readFileSync(path, "utf8"), { filename: path });
      if (errors.length) throw errors[0];
      const scope = `data-v-${createHash("sha256").update(relative(root, path)).digest("hex").slice(0, 8)}`;
      const scoped = descriptor.styles.some((style) => style.scoped);
      const ssr = side === "server";
      const template = { source: descriptor.template?.content ?? "", filename: path, id: scope, scoped, slotted: descriptor.slotted, ssr, ssrCssVars: descriptor.cssVars, isProd: mode === "production", compilerOptions: { scopeId: scoped ? scope : undefined } };
      let code;
      if (descriptor.script || descriptor.scriptSetup) {
        // Only <script setup> can hold the template itself.
        const inline = Boolean(descriptor.scriptSetup && descriptor.template);
        code = sfc.compileScript(descriptor, { id: scope, isProd: mode === "production", inlineTemplate: inline, genDefaultAs: "component", templateOptions: template }).content;
        if (descriptor.template && !inline) code += templateOf(sfc, template, ssr);
      } else code = `const component = {};${templateOf(sfc, template, ssr)}`;
      if (scoped) code += `\ncomponent.__scopeId = ${JSON.stringify(scope)};`;
      if (!ssr) for (const [i, style] of descriptor.styles.entries()) {
        const compiled = sfc.compileStyle({ source: style.content, filename: path, id: scope, scoped: style.scoped, preprocessLang: style.lang });
        if (compiled.errors.length) throw compiled.errors[0];
        styles.set(`${path}?style=${i}`, compiled.code);
        code += `\nimport ${JSON.stringify(`${path}?style=${i}`)};`;
      }
      return { contents: `${code}\nexport default component;`, loader: "ts", resolveDir: dirname(path) };
    });
  },
});

const templateOf = (sfc, options, ssr) => {
  const { code, errors } = sfc.compileTemplate(options);
  if (errors.length) throw errors[0];
  const name = ssr ? "ssrRender" : "render";
  return `\n${code.replace(`export function ${name}`, `function ${name}`)}\ncomponent.${name} = ${name};`;
};

/** Project files import parts of Storybook's own interface, which zbook never shows. Some need a browser to load. */
const nothing = {
  name: "zbook-nothing",
  setup(build) {
    build.onResolve({ filter: /^@storybook\/(addon-docs|blocks)(\/|$)/ }, () => ({ path: "nothing", namespace: "zbook-nothing" }));
    build.onLoad({ filter: /.*/, namespace: "zbook-nothing" }, () => ({ contents: "module.exports = new Proxy({}, { get: (_, name) => (name === \"__esModule\" ? true : () => null) });", loader: "js" }));
  },
};

const files = [".png", ".jpg", ".jpeg", ".gif", ".webp", ".avif", ".svg", ".ico", ".woff", ".woff2", ".ttf", ".otf", ".eot", ".cur", ".pdf", ".mp4", ".webm", ".mp3"];

/** Bundles `entries` into `out` and gives the script and the style sheet that belong to each. */
const bundle = async (side, mode, entries, out) => {
  const server = side === "server";
  // What Vite gives to a project. Other variables of the environment stay out of the scripts.
  const shared = Object.fromEntries(Object.entries(process.env).filter(([name]) => /^(VITE|STORYBOOK)_/.test(name)));
  const env = { ...shared, MODE: mode, DEV: mode === "development", PROD: mode === "production", SSR: server, BASE_URL: "/", STORYBOOK: "true" };
  const define = { "import.meta.env": JSON.stringify(env), "process.env.NODE_ENV": JSON.stringify(mode), ...(server ? {} : { __VUE_OPTIONS_API__: "true", __VUE_PROD_DEVTOOLS__: "false", __VUE_PROD_HYDRATION_MISMATCH_DETAILS__: "true" }) };
  // Stories may write templates as strings, which this build of Vue compiles.
  const alias = server ? {} : { vue: "vue/dist/vue.esm-bundler.js" };
  if (globalThis.Bun) {
    const plugins = [nothing, components(side, mode)];
    if (!server && borrow("vue/compiler-sfc")) plugins.push({ name: "zbook-vue", setup: (build) => build.onResolve({ filter: /^vue$/ }, () => ({ path: createRequire(join(root, "package.json")).resolve(alias.vue) })) });
    const result = await Bun.build({ entrypoints: entries, outdir: out, target: server ? "bun" : "browser", format: "esm", conditions: ["svelte", mode], splitting: !server, minify: mode === "production" && !server, sourcemap: server ? "inline" : mode === "development" ? "linked" : "none", define, publicPath: "/_client/", naming: { entry: "[name].[ext]", chunk: "[name]-[hash].[ext]", asset: "[name]-[hash].[ext]" }, loader: Object.fromEntries(files.map((ending) => [ending, "file"])), plugins, throw: false });
    if (!result.success) throw new Mistake(result.logs.map((log) => (log.position ? `${relative(root, log.position.file)}:${log.position.line}:${log.position.column}: error: ${log.message}\n  ${log.position.lineText}` : String(log.message))).join("\n"));
    const outputs = result.outputs.map((output) => relative(out, output.path));
    return entries.map((entry) => {
      const name = entry.replace(/^.*\/|\.[^.]+$/g, "");
      return { script: `${name}.js`, style: outputs.find((output) => output === `${name}.css`) };
    });
  }
  const esbuild = borrow("esbuild");
  if (!esbuild) return null;
  const relativeAlias = side === "client" && existsSync(join(root, "node_modules/vue")) ? alias : {};
  const result = await esbuild
    .build({
      entryPoints: entries, outdir: out, bundle: true, format: "esm", platform: server ? "node" : "browser", conditions: ["module", "svelte", mode], mainFields: server ? ["module", "main"] : ["browser", "module", "main"], splitting: !server, minify: mode === "production" && !server, sourcemap: server ? "inline" : mode === "development" && "linked", define, alias: relativeAlias, publicPath: "/_client/", jsx: "automatic", jsxDev: false,
      loader: Object.fromEntries([...files.map((ending) => [ending, "file"]), [".js", "jsx"]]), assetNames: "[name]-[hash]", entryNames: "[name]", metafile: true, logLevel: "silent", plugins: [nothing, components(side, mode)], absWorkingDir: root,
      banner: server ? { js: 'import { createRequire as zbookRequire } from "node:module"; const require = zbookRequire(import.meta.url);' } : {},
    })
    .catch((error) => {
      if (!error.errors) throw error;
      const said = error.errors.map(({ location, text }) => (location ? `${location.file}:${location.line}:${location.column + 1}: error: ${text}\n  ${location.lineText}` : `error: ${text}`));
      // Many entries can share the file with the mistake.
      throw new Mistake([...new Set(said)].join("\n"));
    });
  return entries.map((entry) => {
    const output = Object.entries(result.metafile.outputs).find(([, { entryPoint }]) => entryPoint && resolve(entryPoint) === resolve(entry))[1];
    return { script: entry.replace(/^.*\/|\.[^.]+$/g, "") + ".js", style: output.cssBundle && relative(out, resolve(output.cssBundle)) };
  });
};

const build = async (out, mode, hot = false) => {
  const settings = readSettings();
  for (const name of frameworks[settings.framework]) {
    try {
      createRequire(join(root, "package.json")).resolve(name);
    } catch {
      throw new Mistake(`The framework is ${settings.framework}, but the package "${name}" is not installed.`);
    }
  }
  const { stories, pages } = find(settings);
  const entries = join(out, "entry");
  mkdirSync(entries, { recursive: true });
  const from = (path) => JSON.stringify(relative(entries, resolve(path)).replace(/^(?!\.)/, "./"));
  if (settings.project && !existsSync(settings.project)) throw new Mistake(`zbook.json: there is no file "${settings.project}"`);
  const project = settings.project ? `import * as project from ${from(settings.project)};` : "const project = {};";
  const adapter = (name) => JSON.stringify(relative(entries, join(here, name)));
  const server_entry = join(entries, "server.mjs");
  // Each file loads by itself, so that one that cannot leaves the others alone.
  writeFileSync(server_entry, `${project}\nimport * as framework from ${adapter(settings.framework + ".server.js")};\nexport { project, framework };\nexport const files = [\n${stories.map(({ path }) => `  () => import(${from(path)}),`).join("\n")}\n];\n`);
  const client_entries = stories.map(({ path, inside }, i) => {
    const entry = join(entries, `stories-${i}.js`);
    writeFileSync(entry, `${project}\nimport * as file from ${from(path)};\nimport * as framework from ${adapter(settings.framework + ".client.js")};\nimport { start } from ${adapter("client.js")};\nstart(file, ${JSON.stringify(inside)}, project, framework);\n`);
    return entry;
  });
  // In `zbook dev`, Bun hotloads the client: it bundles each story's TSX when the browser asks.
  const hotload = hot && Boolean(globalThis.Bun);
  const [server, clients] = await Promise.all([
    bundle("server", mode, [server_entry], join(out, "server")),
    hotload ? Promise.resolve(client_entries.map((_, i) => ({ script: `stories-${i}.js`, style: `stories-${i}.css` }))) : bundle("client", mode, client_entries, join(out, "client")),
  ]);
  if (!server) {
    const needy = stories.find(({ path }) => /x$/.test(path))?.path ?? (settings.framework === "html" ? undefined : stories[0].path);
    if (needy) throw new Mistake(`${needy} has to be bundled. Install esbuild in this project (npm install --save-dev esbuild), or set "runtime" to "bun" in zbook.json.`);
  }
  if (hotload) {
    mkdirSync(join(out, "client"), { recursive: true });
    writeFileSync(join(out, "hot"), "1");
  }
  writeFileSync(join(out, "manifest.json"), JSON.stringify({ settings, stories, pages, server: server ? "server/server.js" : "entry/server.mjs", clients: clients ?? [] }));
};

/** Bundles one client entry from the TSX as it is now, and writes the script and the style sheet. */
const hotBundle = async (directory, index) => {
  const entry = join(directory, "entry", `stories-${index}.js`);
  const out = join(directory, "client");
  mkdirSync(out, { recursive: true });
  const made = await bundle("client", "development", [entry], out);
  if (!made) throw new Mistake("Bun could not hotload the client.");
  const script = join(out, `stories-${index}.js`);
  const style = join(out, `stories-${index}.css`);
  if (!existsSync(style)) writeFileSync(style, "");
  return { script, style, built: made[0] };
};

/** Serves the hotloaded client on localhost. The port goes to hot.port for zbook. */
const startHot = async (directory) => {
  const manifest = JSON.parse(readFileSync(join(directory, "manifest.json"), "utf8"));
  const pending = new Map();
  const bundleOf = (index) => {
    if (!pending.has(index)) pending.set(index, hotBundle(directory, index).finally(() => pending.delete(index)));
    return pending.get(index);
  };
  const server = Bun.serve({
    hostname: "127.0.0.1",
    port: 0,
    async fetch(req) {
      const name = new URL(req.url).pathname.replace(/^\//, "");
      if (!/^[A-Za-z0-9._-]+$/.test(name)) return new Response("Not found\n", { status: 404 });
      const story = /^stories-(\d+)\.(js|css)(?:\.map)?$/.exec(name);
      try {
        if (story) {
          const index = Number(story[1]);
          if (index >= manifest.stories.length) return new Response("Not found\n", { status: 404 });
          await bundleOf(index);
        }
        const file = join(directory, "client", name);
        if (!existsSync(file)) return new Response("Not found\n", { status: 404 });
        const type = name.endsWith(".css") ? "text/css; charset=utf-8" : name.endsWith(".map") ? "application/json" : "text/javascript; charset=utf-8";
        return new Response(readFileSync(file), { headers: { "content-type": type, "cache-control": "no-store" } });
      } catch (error) {
        return new Response(`${error instanceof Mistake ? error.message : error}\n`, { status: 500, headers: { "content-type": "text/plain; charset=utf-8" } });
      }
    },
  });
  writeFileSync(join(directory, "hot.port"), String(server.port));
};

/** Where an export starts and ends in its file, with the comment before it. */
const sourceOf = (path, text, key) => {
  const start = new RegExp(`^export\\s+(?:const|let|var|function|async function)\\s+${key.replace(/\$/g, "\\$")}\\b`, "m").exec(text)?.index;
  if (start === undefined) return {};
  let depth = 0;
  let end = text.length;
  for (let i = start; i < text.length; i++) {
    const c = text[i];
    if (c === '"' || c === "'" || c === "`") {
      for (i++; i < text.length && text[i] !== c; i++) if (text[i] === "\\") i++;
    } else if (c === "/" && text[i + 1] === "/") i = (text.indexOf("\n", i) + text.length) % text.length || text.length;
    else if (c === "/" && text[i + 1] === "*") i = text.indexOf("*/", i) + 1 || text.length;
    else if ("([{".includes(c)) depth++;
    else if (")]}".includes(c)) depth--;
    else if (depth === 0 && (c === ";" || (c === "\n" && /^\s*(export\b|import\b|\/\*\*|const\b|function\b|\w+\.\w+\s*=)/.test(text.slice(i + 1))))) {
      end = c === ";" ? i + 1 : i;
      break;
    }
  }
  return { source: { path, line: text.slice(0, start).split("\n").length, code: text.slice(start, end).trimEnd() }, comment: commentBefore(text, start) };
};

const commentBefore = (text, at) => {
  const found = /\/\*\*((?:[^*]|\*(?!\/))*)\*\/\s*$/.exec(text.slice(0, at));
  return found ? found[1].replace(/^[ \t]*\* ?/gm, "").trim() : "";
};

const builtin_tags = new Set(["dev", "test", "autodocs", "play-fn", "manifest"]);

const open = async (directory) => {
  const manifest = JSON.parse(readFileSync(join(directory, "manifest.json"), "utf8"));
  const { settings } = manifest;
  const { project: module, framework, files: modules } = await import(pathToFileURL(resolve(directory, manifest.server)).href);
  const project = projectOf(module);
  const stories = new Map();
  const infos = [];
  for (const [i, { path, inside }] of manifest.stories.entries()) {
    const text = readFileSync(path, "utf8");
    const meta_at = text.search(/^(export default\b|const meta\b)/m);
    // The order of a module's exports is that of the alphabet. People expect that of the file.
    const place = (key) => text.search(new RegExp(`^export\\s+(?:const|let|var|function|async function)\\s+${key.replace(/\$/g, "\\$")}\\b`, "m"));
    let loaded;
    let found;
    try {
      loaded = await modules[i]();
      found = storiesOf(loaded, inside, project);
    } catch (error) {
      // It takes the place of the stories that nobody knows.
      const title = titleOf(inside);
      const id = idOf(title, "could-not-load");
      stories.set(id, { problem: trace(error), path });
      infos.push({ id, title, name: "Could not load", tags: [], args: [], source: { path, line: 1, code: text } });
      continue;
    }
    if (!loaded.__namedExportsOrder) found.sort((a, b) => place(a.key) - place(b.key));
    for (const story of found) {
      if (stories.has(story.id)) throw new Mistake(`duplicate story id "${story.id}": used in ${stories.get(story.id).path} and ${path}`);
      stories.set(story.id, { story, path, client: manifest.clients[i] });
      const { source, comment } = sourceOf(path, text, story.key);
      const { docs = {}, zbook = {} } = story.parameters;
      infos.push({
        id: story.id, title: story.title, name: story.name, tags: story.tags.filter((tag) => !builtin_tags.has(tag)), args: describeArgs(story), source,
        about: docs.description?.component ?? (meta_at < 0 ? "" : commentBefore(text, meta_at)),
        description: docs.description?.story ?? comment ?? "",
        ...Object.fromEntries(["canvas", "actions", "steps", "screenshot", "ignored_rules"].filter((name) => zbook[name]).map((name) => [name, zbook[name]])),
      });
    }
  }
  const index = {
    stories: infos,
    globals: globalsOf(project),
    head: settings.head ? readFileSync(settings.head, "utf8") : "",
    assets: settings.assets ?? null,
    public: settings.public ?? null,
    bundles: manifest.clients.length ? join(directory, "client") : null,
    brand: settings.brand ?? {},
    pages: manifest.pages.map((path) => ({ path, text: readFileSync(path, "utf8") })),
  };
  const render = async ({ id, args: changes = [], globals = [] }) => {
    const known = stories.get(id);
    if (!known) return failure("unknown_story", "there is no story with this id");
    if (known.problem) return failure("render_failed", known.problem);
    const { story, client } = known;
    const { args, refused } = applyArgs(story, changes);
    const usable = globals.filter(({ name, value }) => {
      const reason = !index.globals.some((one) => one.name === name) ? "there is no global with this name" : index.globals.find((one) => one.name === name).options.includes(value) ? null : `expected one of: ${index.globals.find((one) => one.name === name).options.join(", ")}`;
      if (reason) refused.push({ name, reason });
      return !reason;
    });
    const on_server = story.parameters.zbook?.server ?? settings.server ?? true;
    if (!on_server && !client) return failure("render_failed", "a story that is drawn in the browser has to be bundled. Install esbuild in this project, or use Bun");
    const { html = "", head = "" } = on_server ? await framework.render(story, await load(story, contextOf(story, args, usable, project))) : {};
    // A string needs no script to come to life.
    const lives = client && !(settings.framework === "html" && on_server);
    const data = JSON.stringify({ id, args: changes, globals: usable, complete: on_server }).replace(/</g, "\\u003c");
    return {
      rendered: {
        html: settings.framework === "html" && on_server ? html : `<div id="zbook-root">${html}</div>`,
        refused,
        head: head + (client?.style ? `<link rel="stylesheet" href="/_client/${client.style}">` : "") + (lives ? `<script type="application/json" id="zbook-story">${data}</script><script type="module" src="/_client/${client.script}"></script>` : ""),
      },
    };
  };
  return { index, render };
};

const failure = (code, message) => ({ failure: { code, message } });

const serve = async (directory) => {
  // Errors then name the lines that people wrote.
  process.setSourceMapsEnabled?.(true);
  if (globalThis.Bun && existsSync(join(directory, "hot"))) await startHot(directory);
  // Only answers may go to standard output.
  for (const name of ["log", "info", "debug"]) console[name] = console.error;
  process.stdout.write = process.stderr.write.bind(process.stderr);
  const answer = (message) => {
    const body = Buffer.from(JSON.stringify(message));
    const frame = Buffer.alloc(4 + body.length);
    frame.writeUInt32LE(body.length);
    body.copy(frame, 4);
    for (let at = 0; at < frame.length; ) {
      try {
        at += writeSync(1, frame, at);
      } catch (error) {
        if (error.code !== "EAGAIN") throw error;
      }
    }
  };
  // Loading belongs to starting, not to the first story. What goes wrong is said when the stories are asked for.
  let book;
  let problem;
  const respond = async (request) => {
    if (request.hello) {
      if (request.hello.version !== version) return failure("version_mismatch", `this adapter speaks protocol ${version}, not ${request.hello.version}`);
      try {
        book = await open(directory);
      } catch (error) {
        problem = failure("render_failed", error instanceof Mistake ? error.message : trace(error));
      }
      return { hello: { version } };
    }
    if (!book) return problem ?? failure("bad_request", "hello comes first");
    try {
      return request.list ? { index: book.index } : await book.render(request.render);
    } catch (error) {
      return failure("render_failed", error instanceof Mistake ? error.message : trace(error));
    }
  };
  let pending = Buffer.alloc(0);
  for await (const chunk of process.stdin) {
    pending = Buffer.concat([pending, chunk]);
    while (pending.length >= 4 && pending.length >= 4 + pending.readUInt32LE(0)) {
      const end = 4 + pending.readUInt32LE(0);
      const request = JSON.parse(pending.subarray(4, end).toString());
      pending = pending.subarray(end);
      answer(await respond(request));
    }
  }
  process.exit(0);
};

/** An error with the lines of the project that led to it, and without those of the adapter. */
const trace = (error) => {
  if (!(error instanceof Error)) return String(error);
  const all = (error.stack ?? "").split("\n").filter((line) => /^\s*at /.test(line) && !/node:|\/\.zbook\/|native/.test(line));
  const own = all.filter((line) => !line.includes("node_modules")).slice(0, 8);
  // When a package fails by itself, its name is all there is to go by.
  const lines = own.length ? own : all.slice(0, 1);
  const missing = /^(document|window|navigator|location|localStorage|HTMLElement) is not defined$/.exec(error.message);
  const hint = missing ? [`There is no ${missing[1]} on the server. If a story can only work in a browser, set parameters.zbook to { server: false }. For all stories, set "server" to false in zbook.json.`] : [];
  return [`${error.name}: ${error.message}`, ...hint, ...lines.map((line) => line.replaceAll(root + "/", "").replaceAll("file://", ""))].join("\n");
};

const [command, directory, mode = "development", hot = ""] = process.argv.slice(2);
try {
  if (command === "build") await build(directory, mode, hot === "hot");
  else if (command === "migrate") await (await import("./migrate.js")).migrate(Mistake, borrow);
  else await serve(directory);
} catch (error) {
  console.error(error instanceof Mistake ? error.message : error);
  process.exit(1);
}
