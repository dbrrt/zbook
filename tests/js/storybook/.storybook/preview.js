export default { decorators: [(story) => `<main>${story()}</main>`], globalTypes: { theme: { defaultValue: "light", toolbar: { items: ["light", "dark"] } } } };
