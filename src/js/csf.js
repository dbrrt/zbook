// Reads story files in Component Story Format 3. It runs on the server and in the browser, and both have to
// come to the same result.

const isPlain = (value) => value !== null && typeof value === "object" && [Object.prototype, null].includes(Object.getPrototypeOf(value));

/** "withHTMLText" becomes "With HTML Text". */
export const nameOf = (key) =>
  key
    .replace(/_/g, " ").replace(/-/g, " ").replace(/\./g, " ")
    .replace(/([^\n])([A-Z])([a-z])/g, "$1 $2$3")
    .replace(/([a-z])([A-Z])/g, "$1 $2")
    .replace(/([a-z])([0-9])/gi, "$1 $2")
    .replace(/([0-9])([a-z])/gi, "$1 $2")
    .replace(/(\s|^)(\w)/g, (_, before, letter) => before + letter.toUpperCase())
    .replace(/ +/g, " ").trim();

const slug = (text) =>
  text.toLowerCase().replace(/[ ’–—―′¿'`~!@#$%^&*()_|+\-=?;:'",.<>{}[\]\\/]/gi, "-").replace(/-+/g, "-").replace(/^-+/, "").replace(/-+$/, "");

export const idOf = (title, name) => `${slug(title)}--${slug(name)}`;

/** The title of a file that has none: its path, without the parts that say nothing. */
export const titleOf = (path) => {
  const parts = path.split("/").filter(Boolean);
  const last = parts.pop().replace(/(?:[.](?:story|stories))?([.][^.]+)$/i, "");
  const same = parts.length > 0 && parts.at(-1).toLowerCase() === last.toLowerCase();
  return (/^(index|story|stories)$/i.test(last) && parts.length > 0 ? parts : same ? [...parts.slice(0, -1), last] : [...parts, last]).join("/");
};

/** Later sets win. Plain objects are merged, everything else is replaced. */
export const merge = (...sets) => {
  const result = {};
  for (const set of sets) {
    for (const [key, value] of Object.entries(set ?? {})) {
      if (value === undefined) result[key] ??= undefined;
      else result[key] = isPlain(value) && isPlain(result[key]) ? merge(result[key], value) : value;
    }
  }
  return result;
};

const list = (value) => (value === undefined || value === null ? [] : Array.isArray(value) ? value : [value]);

/** Tags such as "!stable" take an earlier one away. */
const tagsOf = (...sets) => {
  const tags = new Set();
  for (const tag of sets.flatMap(list)) if (tag.startsWith("!")) tags.delete(tag.slice(1));
  else tags.add(tag);
  return [...tags];
};

const kindOf = (value) => (value === undefined ? undefined : Array.isArray(value) ? "array" : value instanceof Date ? "date" : typeof value === "object" ? "object" : typeof value);

const typesOf = (project, meta, story, args) => {
  const declared = merge(project.argTypes, meta.argTypes, story.argTypes);
  const types = {};
  for (const key of new Set([...Object.keys(args), ...Object.keys(declared)])) {
    const own = declared[key] ?? {};
    const type = typeof own.type === "string" ? { name: own.type } : own.type;
    const control = typeof own.control === "string" ? { type: own.control } : own.control;
    types[key] = { ...own, type: type ?? (kindOf(args[key]) && { name: kindOf(args[key]) }), control };
  }
  return types;
};

const matches = (rule, key) => rule !== undefined && (Array.isArray(rule) ? rule.includes(key) : new RegExp(rule).test(key));

/** The stories of a file, as `module` is what it exports. `path` is relative to the directory of the stories. */
export const storiesOf = (module, path, project = {}) => {
  const meta = module.default;
  if (!meta || typeof meta !== "object") throw new Error(`${path}: the default export has to be an object, such as { title: "Forms/Button" }`);
  const title = meta.title ?? titleOf(path);
  const keys = Object.keys(module).filter((key) => key !== "default" && key !== "__namedExportsOrder" && key !== "__esModule" && (meta.includeStories === undefined || matches(meta.includeStories, key)) && !matches(meta.excludeStories, key));
  // A module lists its exports by name. Those who want another order say so.
  const order = module.__namedExportsOrder ?? keys;
  const stories = [];
  for (const key of order.filter((one) => keys.includes(one))) {
    const own = module[key];
    if (own === null || !["object", "function"].includes(typeof own)) continue;
    const story = typeof own === "function" ? Object.assign({ render: own }, own.story, own) : own;
    const parameters = merge(project.parameters, meta.parameters, story.parameters);
    const args = { ...project.args, ...meta.args, ...story.args };
    stories.push({
      key,
      id: idOf(meta.id ?? title, nameOf(key)),
      title,
      name: story.name ?? story.storyName ?? nameOf(key),
      tags: tagsOf(project.tags, meta.tags, story.tags),
      component: story.component ?? meta.component,
      parameters,
      args,
      argTypes: typesOf(project, meta, story, args),
      globals: { ...meta.globals, ...story.globals },
      loaders: [...list(project.loaders), ...list(meta.loaders), ...list(story.loaders)],
      // The first is the innermost.
      decorators: [...list(story.decorators), ...list(meta.decorators), ...list(project.decorators)],
      render: story.render ?? meta.render ?? project.render,
      play: story.play ?? meta.play,
    });
  }
  return stories;
};

const optionText = (option) => (typeof option === "string" ? option : option === undefined ? "undefined" : JSON.stringify(option) ?? String(option));
const optionsOf = (type) => type.options ?? (type.type?.name === "enum" ? type.type.value : undefined);

const typeOf = (type) => {
  const options = optionsOf(type);
  if (type.control === false || type.control?.disable) return "unsupported";
  if (options) return "choice";
  const control = type.control?.type;
  const byControl = { text: "text", color: "text", date: "text", number: "number", range: "number", boolean: "boolean", object: "json", file: "unsupported" }[control];
  if (byControl) return byControl;
  return { string: "text", date: "text", number: "number", boolean: "boolean", array: "json", object: "json" }[type.type?.name] ?? "unsupported";
};

const textOf = (kind, value) => {
  if (value === undefined || value === null) return null;
  if (kind === "json") return JSON.stringify(value);
  if (kind === "choice") return optionText(value);
  return value instanceof Date ? value.toISOString() : String(value);
};

/** A slider needs its ends, and a date without a time is all that the browser's control can hold. */
const controlOf = ({ control }, kind, value) => {
  if (kind === "number" && control?.type === "range") return { control: "range", min: control.min ?? 0, max: control.max ?? 100, step: control.step ?? 1 };
  if (kind === "text" && control?.type === "color") return { control: "color" };
  if (kind === "text" && control?.type === "date" && /^(\d{4}-\d\d-\d\d)?$/.test(value ?? "")) return { control: "date" };
  return {};
};

/** What the protocol says about each argument. */
export const describeArgs = (story) =>
  Object.entries(story.argTypes)
    .filter(([, type]) => !type.table?.disable)
    .map(([name, type]) => {
      const kind = typeOf(type);
      const value = kind === "unsupported" ? null : textOf(kind, story.args[name]);
      const shown = type.table?.type?.summary ?? type.type?.name;
      const initial = type.table?.defaultValue?.summary;
      return {
        name,
        type: kind,
        optional: kind !== "unsupported" && value === null,
        value,
        options: kind === "choice" ? optionsOf(type).map(optionText) : [],
        start: kind === "json" ? (type.type?.name === "array" ? "[]" : "{}") : null,
        ...controlOf(type, kind, value),
        group: type.table?.category ?? "",
        note: kind === "unsupported" ? type.type?.name ?? "this value" : "",
        description: type.description ?? "",
        written: shown === undefined ? null : { type: String(shown), default: initial === undefined ? (value ?? "") : String(initial) },
      };
    });

const parse = (type, kind, text) => {
  if (kind === "text") return type.control?.type === "date" || type.type?.name === "date" ? new Date(text) : text;
  if (kind === "boolean") return text === "true" ? true : text === "false" ? false : undefined;
  if (kind === "number") return text.trim() !== "" && Number.isFinite(Number(text)) ? Number(text) : undefined;
  if (kind === "choice") return optionsOf(type).find((option) => optionText(option) === text);
  try {
    return JSON.parse(text);
  } catch {
    return undefined;
  }
};

const expected = { boolean: "expected true or false", number: "expected a number", json: "expected JSON" };

/** The story's arguments with `settings` applied, and the settings that could not be. */
export const applyArgs = (story, settings) => {
  const args = { ...story.args };
  const refused = [];
  for (const { name, value } of settings) {
    const type = Object.hasOwn(story.argTypes, name) ? story.argTypes[name] : undefined;
    const kind = type && typeOf(type);
    if (!type) refused.push({ name, reason: "there is no argument with this name" });
    else if (kind === "unsupported") refused.push({ name, reason: "it can be set in the story only" });
    else if (value === null) {
      if (story.args[name] !== undefined && story.args[name] !== null) refused.push({ name, reason: "it needs a value" });
    } else {
      const parsed = parse(type, kind, value);
      if (parsed === undefined && !(kind === "choice" && optionsOf(type).map(optionText).includes(value))) refused.push({ name, reason: expected[kind] ?? `expected one of: ${optionsOf(type).map(optionText).join(", ")}` });
      else args[name] = parsed;
    }
  }
  return { args, refused };
};

/** The project's globals. The first option of each is its default. */
export const globalsOf = (project = {}) =>
  Object.entries(project.globalTypes ?? {}).flatMap(([name, type]) => {
    const items = (type.toolbar?.items ?? type.options ?? []).map((item) => String(isPlain(item) ? item.value : item)).filter((item) => item !== "undefined");
    const first = project.initialGlobals?.[name] ?? project.globals?.[name] ?? type.defaultValue;
    const options = first === undefined ? items : [String(first), ...items.filter((item) => item !== String(first))];
    return options.length ? [{ name, options }] : [];
  });

/** What render functions, decorators, and loaders are given. */
export const contextOf = (story, args, chosen, project = {}) => {
  const globals = { ...project.globals, ...project.initialGlobals };
  for (const { name, options } of globalsOf(project)) globals[name] = options[0];
  for (const { name, value } of chosen) globals[name] = value;
  Object.assign(globals, story.globals);
  const mapped = { ...args };
  for (const [name, { mapping }] of Object.entries(story.argTypes)) {
    const key = mapping && Object.hasOwn(args, name) ? args[name] : undefined;
    if (key !== undefined && Object.hasOwn(mapping, key)) mapped[name] = mapping[key];
  }
  return {
    id: story.id, name: story.name, title: story.title, kind: story.title, story: story.name, component: story.component, componentId: story.id.split("--")[0],
    tags: story.tags, parameters: story.parameters, argTypes: story.argTypes, initialArgs: story.args, initialGlobals: globals,
    args: mapped, unmappedArgs: args, globals, loaded: {}, viewMode: "story", hooks: {}, abortSignal: new AbortController().signal,
  };
};

export const load = async (story, context) => {
  for (const loader of story.loaders) Object.assign(context.loaded, await loader(context));
  return context;
};

/** Wraps `render` with the story's decorators, for frameworks where a decorator is a plain function. */
export const decorate = (render, decorators) =>
  decorators.reduce(
    (inner, decorator) => (context) => decorator((update) => inner(update && typeof update === "object" && ("args" in update || "globals" in update || "parameters" in update) ? { ...context, ...update, args: { ...context.args, ...update.args } } : context), context),
    render,
  );

/** A project file exports its settings by default, or one by one. */
export const projectOf = (module) => {
  const settings = module?.default;
  return settings && typeof settings === "object" ? { ...module, ...settings } : { ...module };
};
