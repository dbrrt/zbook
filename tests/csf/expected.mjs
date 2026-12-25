// Writes expected.json with Storybook itself. It has to run again only when stories.js or the version changes:
// copy this directory to a place where `npm install storybook@11.1.0` was run, and run it there.
import { writeFileSync } from "node:fs";
import { normalizeProjectAnnotations, normalizeStory, prepareMeta, prepareStory, userOrAutoTitleFromSpecifier } from "storybook/preview-api";
import { isExportStory, toId, storyNameFromExport } from "storybook/internal/csf";
import { files, project } from "./stories.js";
import { summary } from "./summary.mjs";

const settings = normalizeProjectAnnotations(project);
const specifier = { directory: "./src", files: "**/*.stories.js", titlePrefix: "", importPathMatcher: /^\.\/src\/.*\.stories\.js$/ };
const found = [];
for (const [path, module] of Object.entries(files)) {
  const title = userOrAutoTitleFromSpecifier(path, specifier, module.default.title);
  const meta = { ...module.default, title, id: module.default.id ?? undefined };
  for (const key of Object.keys(module).filter((one) => one !== "default" && isExportStory(one, module.default))) {
    const file = { ...meta, id: toId(meta.id ?? title, "x").replace(/--x$/, "") };
    const story = prepareStory(normalizeStory(key, module[key], file), file, settings);
    found.push(summary({ ...story, id: toId(meta.id ?? title, storyNameFromExport(key)), args: story.initialArgs }));
  }
}
writeFileSync(new URL("expected.json", import.meta.url), JSON.stringify(found, null, 1) + "\n");
