// What has to be the same in Storybook and zbook. Storybook adds tags of its own.
const added = new Set(["dev", "test", "play-fn", "manifest"]);
export const summary = ({ id, title, name, tags, args, parameters, argTypes }) => ({
  id, title, name,
  tags: tags.filter((tag) => !added.has(tag)).sort(),
  args,
  nested: parameters.nested,
  kept: parameters.kept,
  argTypes: Object.fromEntries(Object.keys(argTypes).sort().map((key) => [key, { description: argTypes[key].description, type: argTypes[key].type?.name, options: argTypes[key].options }])),
});
