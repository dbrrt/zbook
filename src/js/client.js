// Brings the HTML that the server wrote to life, with the same story and the same arguments.
import { applyArgs, contextOf, load, projectOf, storiesOf } from "./csf.js";

const tell = (type, args) => {
  let data;
  try {
    data = JSON.stringify(args.map((one) => (one instanceof Event ? { type: one.type } : one?.nativeEvent instanceof Event ? { type: one.type } : one)));
  } catch {
    data = "(cannot be shown)";
  }
  parent.postMessage({ zbook: "action", type, target: "", data: data.slice(0, 2000) }, location.origin);
};

export const start = async (...all) => {
  try {
    await draw(...all);
    document.documentElement.dataset.zbook = "ready";
  } catch (error) {
    document.documentElement.dataset.zbook = "failed";
    throw error;
  }
};

const draw = async (module, path, settings, framework) => {
  const { id, args: changes, globals, complete } = JSON.parse(document.getElementById("zbook-story").textContent);
  const project = projectOf(settings);
  const story = storiesOf(module, path, project).find((one) => one.id === id);
  const { args } = applyArgs(story, changes);
  // Handlers that the story leaves out are logged.
  const events = story.parameters.actions?.argTypesRegex;
  for (const [name, type] of Object.entries(story.argTypes)) {
    if (args[name] === undefined && (type.action || type.type?.name === "function" || (events && new RegExp(events).test(name)))) args[name] = (...values) => tell(type.action ?? name, values);
  }
  const root = document.getElementById("zbook-root");
  const context = await load(story, contextOf(story, args, globals, project));
  context.canvasElement = root;
  await framework.show(root, story, context, complete);
};
