// Stories that return their HTML as a string.
import { decorate } from "./csf.js";

export const render = async (story, context) => {
  const show = story.render ?? (typeof story.component === "function" ? (args) => story.component(args) : null);
  if (!show) throw new Error("the story has nothing to render. Give it a render function that returns HTML");
  const result = await decorate((inner) => show(inner.args, inner), story.decorators)(context);
  if (typeof result !== "string") throw new Error("the story returned something that is not a string. To build elements in the browser instead, set parameters.zbook to { server: false }");
  return { html: result };
};
