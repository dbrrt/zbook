import { createRoot, hydrateRoot } from "react-dom/client";
import { elementOf } from "./react.js";

export const show = async (root, story, context, complete) => {
  const element = elementOf(story, context);
  // Shows up in the console, and fails `zbook test`.
  if (complete) hydrateRoot(root, element, { onRecoverableError: (error) => reportError(error) });
  else createRoot(root).render(element);
  await new Promise((drawn) => requestAnimationFrame(() => setTimeout(drawn)));
};
