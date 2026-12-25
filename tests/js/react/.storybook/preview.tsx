import "./global.css";
import type { ReactNode } from "react";
export default {
  globalTypes: { theme: { defaultValue: "light", toolbar: { items: ["dark", { value: "light", title: "Light" }] } } },
  parameters: { actions: { argTypesRegex: "^on[A-Z].*" } },
  decorators: [(Story: () => ReactNode, { globals }: { globals: Record<string, string> }) => <div data-theme={globals.theme}><Story /></div>],
};
