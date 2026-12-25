// Runs the projects in this directory on every runtime that is installed:
//   node check.mjs <zbook> <directory for copies>
// The frameworks need `npm ci` in their directories first. What is missing is reported as SKIPPED.
import { execFile, execFileSync } from "node:child_process";
import { cpSync, existsSync, mkdirSync, readFileSync, readdirSync, symlinkSync, writeFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const [zbook, out] = process.argv.slice(2).map((path) => resolve(path));
const has = (name) => {
  try {
    return Boolean(execFileSync(name, ["--version"]));
  } catch {
    return false;
  }
};
const run = (cwd, ...args) => new Promise((done) => execFile(zbook, args, { cwd, timeout: 90_000 }, (error, stdout, stderr) => done({ code: error ? error.code : 0, text: stdout + stderr })));
const snapshots = (directory) => Object.fromEntries(readdirSync(join(directory, "snapshots")).filter((name) => name.endsWith(".html")).sort().map((name) => [name, readFileSync(join(directory, "snapshots", name), "utf8")]));

let failed = false;
const complain = (what, text = "") => {
  failed = true;
  console.error(`FAILED: ${what}\n${text}`);
};
const runtimes = ["node", "bun"].filter((name) => has(name) || console.log(`SKIPPED: ${name} is not installed.`));
await Promise.all(
  ["html", "react", "vue", "svelte"].map(async (framework) => {
    const source = join(here, framework);
    if (framework !== "html" && !existsSync(join(source, "node_modules"))) return console.log(`SKIPPED: ${framework} needs "npm ci" in ${source}.`);
    const made = await Promise.all(
      runtimes.map(async (runtime) => {
        const copy = join(out, `${framework}-${runtime}`);
        mkdirSync(copy, { recursive: true });
        cpSync(source, copy, { recursive: true, filter: (path) => !/node_modules|\.zbook$|package-lock/.test(path) });
        if (existsSync(join(source, "node_modules"))) symlinkSync(join(source, "node_modules"), join(copy, "node_modules"));
        const settings = JSON.parse(readFileSync(join(source, "zbook.json"), "utf8"));
        writeFileSync(join(copy, "zbook.json"), JSON.stringify({ ...settings, runtime }));
        const { code, text } = await run(copy, "test", "--update", "--jobs", "2");
        // One story in these has to fail, and to say where.
        const broken = framework === "html" || framework === "react";
        if (code !== (broken ? 1 : 0) || !text.includes(` ${broken ? 1 : 0} failed.`) || (broken && !/no such \w+\n +at .*\(src\/.*\.stories\.\w+:\d+/.test(text))) complain(`${framework} on ${runtime}`, text);
        else console.log(`${framework} on ${runtime}: ${text.trim().split("\n").at(-1)}`);
        return existsSync(join(copy, "snapshots")) ? snapshots(copy) : {};
      }),
    );
    if (made.length === 2 && JSON.stringify(made[0]) !== JSON.stringify(made[1])) complain(`${framework} gives other HTML on Bun than on Node`);
  }),
);
process.exit(failed ? 1 : 0);
