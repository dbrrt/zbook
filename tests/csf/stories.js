// Story files that Storybook and zbook have to read in the same way. See expected.mjs.
export const project = {
  render: () => "",
  args: { fromProject: "p", shared: "project" },
  argTypes: { shared: { description: "project", control: "text" } },
  parameters: { nested: { a: 1, list: [1, 2] }, kept: true },
  tags: ["base", "gone"],
};

export const files = {
  "./src/Forms/Button.stories.js": {
    default: { title: "Forms/Button!", args: { label: "Hi", shared: "file" }, argTypes: { size: { options: ["s", "m", "l"] }, label: { description: "file" } }, parameters: { nested: { b: 2, list: [3] } }, tags: ["!gone", "stable"] },
    Primary: {},
    withHTMLText: { args: { label: "<b>", count: 3, on: false, list: ["a", { b: 1 }], when: null } },
    veryLong: { name: "Something -- else" },
    v2Button: { args: { size: "m", options: { deep: { x: 1 } } }, argTypes: { size: { control: "select" } } },
    IconXL2: { tags: ["!stable"] },
    a1b2: {},
    with$dollar: {},
    snake_case_name: {},
    Über: {},
    Function: () => "x",
  },
  "./src/Layout/Card/Card.stories.js": { default: {}, Empty: {}, Full: { args: { title: "t" } } },
  "./src/Layout/Grid/index.stories.js": { default: { includeStories: /^Show/ }, ShowOne: {}, hidden: {} },
  "./src/list.stories.js": { default: { id: "own-id", title: "Data | List", excludeStories: ["helper"] }, One: {}, helper: {}, Two: { storyName: "Old name" } },
};
