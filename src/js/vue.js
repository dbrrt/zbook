import { h } from "vue";

/** The story as one component, inside its decorators. */
export const componentOf = (story, context) => {
  const own = story.render ? story.render(context.args, context) : story.component;
  if (!own) throw new Error("the story has nothing to render. Give it a component or a render function");
  let inner = story.render ? own : { render: () => h(own, context.args) };
  for (const decorator of story.decorators) {
    const story_component = inner;
    const outer = decorator(() => story_component, context);
    inner = outer === story_component ? outer : { ...outer, components: { ...outer.components, story: story_component } };
  }
  return inner;
};
