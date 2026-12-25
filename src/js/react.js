import { createElement } from "react";
import { decorate } from "./csf.js";

/** The story as one element. Its decorators and render function may use hooks. */
export const elementOf = (story, context) => {
  if (!story.render && !story.component) throw new Error("the story has nothing to render. Give it a component or a render function");
  const render = decorate((inner) => (story.render ? story.render(inner.args, inner) : createElement(story.component, inner.args)), story.decorators);
  return createElement(function Story() {
    return render(context);
  });
};
