import { decorate } from "./csf.js";

export const show = async (root, story, context, complete) => {
  if (complete) return;
  const render = story.render ?? ((args) => story.component(args));
  const result = await decorate((inner) => render(inner.args, inner), story.decorators)(context);
  if (typeof result === "string") root.innerHTML = result;
  else root.replaceChildren(result);
};
