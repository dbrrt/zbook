// Reads the settings of a Storybook project, writes zbook.json, and lists what does not carry over.
import { existsSync, readFileSync, readdirSync, writeFileSync } from "node:fs";
import { join, relative, resolve } from "node:path";
import { pathToFileURL } from "node:url";

const first = (directory, name, endings) => endings.map((ending) => join(directory, `${name}.${ending}`)).find((path) => existsSync(path));
const scripts = ["ts", "tsx", "mts", "js", "jsx", "mjs", "cjs", "cts"];

/** What a story file or the project file can use that zbook does not have. */
const unsupported = [
  [/^\s*play\s*[:(]|\.play\s*=|^\s*async play\s*\(/, "play functions do not run. Write them as steps, in parameters.zbook.steps"],
  [/\bbeforeEach\s*[:(]|\bbeforeAll\s*[:(]|\bafterEach\s*[:(]/, "beforeEach, beforeAll, and afterEach do not run. Use a loader or a decorator"],
  [/\bstoriesOf\s*\(/, "storiesOf is not read. Export the stories instead"],
  [/\b(preview|meta)\.(meta|story|type|extend)\s*[(<]|\bdefinePreview\s*\(/, "stories made with definePreview are not read. Export plain objects instead"],
  [/from\s+["']storybook\/preview-api["']|from\s+["']@storybook\/(preview-api|client-api|addons)["']/, "hooks of Storybook, such as useArgs, do not work"],
  [/^\s*backgrounds\s*:/, "parameters.backgrounds is not read. The toolbar has backgrounds of its own"],
  [/^\s*viewport\s*:/, "parameters.viewport is not read. Set the size with parameters.zbook.canvas"],
  [/^\s*layout\s*:/, "parameters.layout is not read. Add the space in a decorator"],
  [/^\s*storySort\s*:/, "storySort is not read. Stories are in the order of their files"],
  [/^\s*subcomponents\s*:/, "subcomponents are not shown"],
  [/\bimport\.meta\.(glob|hot)\b/, "import.meta.glob and import.meta.hot belong to Vite"],
];

const walk = (directory) =>
  readdirSync(directory, { withFileTypes: true })
    .sort((a, b) => (a.name < b.name ? -1 : 1))
    .flatMap((entry) => (entry.name.startsWith(".") || entry.name === "node_modules" ? [] : entry.isDirectory() ? walk(join(directory, entry.name)) : [join(directory, entry.name)]));

/** Node runs TypeScript, but not an import of a type that does not say it is one. The project's esbuild does. */
const read = async (path, borrow) => {
  try {
    return await import(pathToFileURL(resolve(path)).href);
  } catch (error) {
    const esbuild = globalThis.Bun ? null : borrow("esbuild");
    if (!esbuild) throw error;
    const outfile = resolve(".zbook/main.mjs");
    esbuild.buildSync({ entryPoints: [path], bundle: true, packages: "external", format: "esm", platform: "node", outfile, logLevel: "silent" });
    return import(pathToFileURL(outfile).href);
  }
};

export const migrate = async (Mistake, borrow) => {
  const from = ".storybook";
  if (!existsSync(from)) throw new Mistake('There is no directory ".storybook" here.');
  if (existsSync("zbook.json")) throw new Mistake("There already is a zbook.json, so nothing was changed.");
  const main = first(from, "main", scripts);
  if (!main) throw new Mistake('There is no main file in ".storybook".');
  let config;
  try {
    const module = await read(main, borrow);
    config = module.default?.default ?? module.default ?? module;
  } catch (error) {
    throw new Mistake(`${main} could not be read. Install the packages of the project first.\n${error.message}`);
  }
  // What was found, and where.
  const lost = new Map();
  const lose = (what, where) => lost.set(what, [...(lost.get(what) ?? []), where]);
  const settings = {};

  const entries = typeof config.stories === "function" ? await config.stories([]) : config.stories ?? [];
  const directories = new Set();
  for (const entry of entries) {
    const glob = typeof entry === "string" ? entry : join(entry.directory, entry.files ?? "**/*.stories.*");
    if (entry.titlePrefix) lose("titlePrefix is not read. Stories that have no title get other addresses", main);
    if (/\.mdx$/.test(glob)) continue;
    // The part before the first piece that is a pattern.
    const parts = glob.split("/");
    const pattern = parts.findIndex((part) => /[*?[\]{}()!@+]/.test(part));
    const directory = relative(".", resolve(from, parts.slice(0, pattern < 0 ? -1 : pattern).join("/"))) || ".";
    if (directory.startsWith("..")) lose(`stories outside of this directory are not read: ${glob}`, main);
    else if (existsSync(directory)) directories.add(directory);
    else lose(`there is no directory for the stories in ${glob}`, main);
  }
  // A directory inside another one would give the same stories twice.
  const kept = [...directories].filter((one) => ![...directories].some((other) => other !== one && (other === "." || one.startsWith(`${other}/`))));
  if (!kept.length) throw new Mistake(`${main} names no directory with stories.`);
  settings.stories = kept.length === 1 ? kept[0] : kept;

  const framework = typeof config.framework === "string" ? config.framework : config.framework?.name ?? "";
  const known = ["react", "vue", "svelte", "html"].find((name) => new RegExp(`/(${name})(3)?(-|$)|/nextjs|/${name}kit`).test(framework) && (name === "react" || !framework.includes("nextjs")));
  if (!known) throw new Mistake(`The framework "${framework}" is not supported. zbook reads stories for React, Vue, Svelte, and HTML.`);
  settings.framework = known;
  if (/nextjs|sveltekit/.test(framework)) lose(`${framework} replaces modules of the framework, such as its router. zbook does not`, main);

  const preview = first(from, "preview", scripts);
  if (preview) settings.project = preview;
  if (existsSync(join(from, "preview-head.html"))) settings.head = join(from, "preview-head.html");
  if (existsSync(join(from, "preview-body.html"))) lose("markup for the body is not read", join(from, "preview-body.html"));
  if (first(from, "manager", scripts)) lose("changes to Storybook's own interface are not read. zbook.json has brand", first(from, "manager", scripts));
  if (existsSync(join(from, "manager-head.html"))) lose("markup for Storybook's own interface is not read", join(from, "manager-head.html"));

  const statics = (config.staticDirs ?? []).map((one) => (typeof one === "string" ? { from: one, to: "/" } : one));
  for (const { from: directory, to } of statics) {
    const path = relative(".", resolve(from, directory));
    if (!settings.public && to === "/" && !path.startsWith("..")) settings.public = path;
    else lose(`only one directory of static files is served, and from the root: ${directory}`, main);
  }
  for (const addon of config.addons ?? []) {
    const name = typeof addon === "string" ? addon : addon.name;
    // These have a counterpart.
    if (!/addon-(a11y|docs|essentials|links|actions|controls|interactions|measure|outline|toolbars|vitest|onboarding|backgrounds|viewport)$/.test(name)) lose(`the addon ${name} is not loaded`, main);
  }
  for (const name of ["viteFinal", "webpackFinal", "webpack", "babel", "swc", "env", "previewHead", "previewBody", "previewAnnotations", "refs"]) if (config[name]) lose(`${name} is not read`, main);
  for (const name of ["ts", "js", "mts", "mjs"].map((ending) => `vite.config.${ending}`)) if (existsSync(name)) lose("the settings of Vite are not read. Import aliases can be set as paths in tsconfig.json", name);

  let files = 0;
  let mocks = false;
  for (const path of [...(preview ? [preview] : []), ...kept.flatMap(walk)]) {
    const story = /\.stories\.[cm]?[jt]sx?$/.test(path);
    if (path.endsWith(".mdx")) lose("MDX is not read. Pages are written in Markdown, and show stories with {{story id}}", path);
    if (!story && path !== preview) continue;
    if (story) files++;
    const text = readFileSync(path, "utf8");
    if (/from\s+["']msw(-storybook-addon)?["'/]/.test(text)) mocks = true;
    text
      .split("\n")
      .forEach((line, i) => {
        if (/^\s*(\/\/|\*|\/\*)/.test(line)) return;
        for (const [rule, what] of unsupported) if (rule.test(line)) lose(what, `${path}:${i + 1}`);
      });
  }
  if (mocks) {
    settings.server = false;
    lose("MSW answers requests in a browser only, so every story is drawn there and not on the server. Without MSW, remove server from zbook.json", "zbook.json");
  }
  writeFileSync("zbook.json", JSON.stringify(settings, null, 2) + "\n");
  console.log(`Wrote zbook.json for ${files} ${files === 1 ? "file" : "files"} with stories.`);
  if (lost.size) console.log(`\nThis does not carry over:\n${[...lost].map(([what, where]) => `\n- ${what}\n${where.map((one) => `    ${one}`).join("\n")}`).join("\n")}`);
  console.log("\nNext, run: zbook dev");
};
