export default {
  stories: ["../src/**/*.mdx", "../src/**/*.stories.@(js|jsx)", { directory: "../src/parts", titlePrefix: "Parts" }],
  staticDirs: ["../static", { from: "../more", to: "/more" }],
  addons: ["@storybook/addon-a11y", { name: "some-addon" }],
  framework: { name: "@storybook/html-vite", options: {} },
  viteFinal: (config) => config,
};
