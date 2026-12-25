// Compares how zbook reads story files with what Storybook made of them.
import { deepStrictEqual, strictEqual } from "node:assert";
import { readFileSync } from "node:fs";
import { applyArgs, describeArgs, storiesOf } from "../../src/js/csf.js";
import { files, project } from "./stories.js";
import { summary } from "./summary.mjs";

const plain = (value) => JSON.parse(JSON.stringify(value));
const found = Object.entries(files).flatMap(([path, module]) => storiesOf(module, path.replace("./src/", ""), project));
const expected = JSON.parse(readFileSync(new URL("expected.json", import.meta.url), "utf8"));
deepStrictEqual(plain(found.map(summary)), expected);

const html = found.find(({ id }) => id === "forms-button--with-html-text");
const change = (name, value) => {
  const { args, refused } = applyArgs(html, [{ name, value }]);
  return refused[0]?.reason ?? args[name];
};
strictEqual(change("count", "4.5"), 4.5);
strictEqual(change("count", "four"), "expected a number");
strictEqual(change("on", "true"), true);
strictEqual(change("on", "1"), "expected true or false");
strictEqual(change("size", "l"), "l");
strictEqual(change("size", "xl"), "expected one of: s, m, l");
deepStrictEqual(change("list", "[1]"), [1]);
strictEqual(change("list", "["), "expected JSON");
strictEqual(change("list", null), "it needs a value");
strictEqual(change("__proto__", "x"), "there is no argument with this name");
strictEqual(describeArgs(html).find(({ name }) => name === "list").value, '["a",{"b":1}]');
console.log(`${found.length} stories are read as Storybook reads them.`);
