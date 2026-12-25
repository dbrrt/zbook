import type { ReactNode } from "react";
import { Suspense, use } from "react";
import { Counter, type CounterProps } from "./Counter";

/** Counts **clicks**. */
const meta = {
  component: Counter,
  title: "Forms/Counter",
  tags: ["stable", "autodocs"],
  args: { label: "Clicks", start: 1 },
  argTypes: { kind: { options: ["plain", "loud"], control: "radio", description: "How it looks." }, onChange: { type: "function" } },
};
export default meta;
type Story = { args?: Partial<CounterProps>; [key: string]: unknown };

export const Primary: Story = {};
/** With more to say; it has "quotes" and {braces}. */
export const WithHTMLTags: Story = { args: { tags: ["a", "<b>"], kind: "loud" } };
export const Decorated: Story = { decorators: [(S: () => ReactNode) => <section><S /></section>], name: "In a section" };
const later = new Promise<string>((ok) => setTimeout(() => ok("Loaded later"), 20));
export const Suspended: Story = { render: (args: CounterProps) => <Suspense fallback="Loading"><Later {...args} /></Suspense> };
function Later(args: CounterProps) { return <Counter {...args} label={use(later)} />; }
export const Loaded: Story = { loaders: [async () => ({ label: "From a loader" })], render: (args: CounterProps, { loaded }: { loaded: { label: string } }) => <Counter {...args} label={loaded.label} /> };
export const Broken: Story = { render: () => { throw new Error("no such thing"); } };
export const Clicks: Story = { parameters: { zbook: { steps: [
  { click: { role: { type: "button", name: "Count 1" } } },
  { expect: { element: { css: "button" }, is: { text: "Count 2" } } },
] } } };
