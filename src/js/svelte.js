import Layers from "./Layers.svelte";

const layerOf = (result) => (typeof result === "function" ? { Component: result, props: {} } : { Component: result?.Component, props: result?.props ?? {} });

export const Story = Layers;

export const propsOf = (story, context) => {
  const own = story.render ? layerOf(story.render(context.args, context)) : { Component: story.component, props: context.args };
  if (!own.Component) throw new Error("the story has nothing to render. Give it a component");
  const layers = [own];
  for (const decorator of story.decorators) {
    const inner = () => layers[0];
    const layer = layerOf(decorator(inner, context));
    if (layer.Component && layer.Component !== layers[0].Component) layers.unshift(layer);
  }
  return { layers };
};
