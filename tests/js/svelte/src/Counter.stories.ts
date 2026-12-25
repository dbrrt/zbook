import Counter from "./Counter.svelte";
import Section from "./Section.svelte";

/** Counts **clicks**. */
const meta = {
  component: Counter,
  title: "Forms/Counter",
  tags: ["stable", "autodocs"],
  args: { label: "Clicks", start: 1 },
  argTypes: { kind: { options: ["plain", "loud"], control: "radio", description: "How it looks." } },
};
export default meta;

export const Primary = {};
/** With more to say. */
export const WithHTMLTags = { args: { tags: ["a", "<b>"], kind: "loud" } };
export const Clicks = { parameters: { zbook: { steps: [
  { click: { role: { type: "button", name: "Count 1" } } },
  { expect: { element: { css: "button" }, is: { text: "Count 2" } } },
] } } };
export const Decorated = { name: "In a section", decorators: [() => Section] };
