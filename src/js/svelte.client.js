import { flushSync, hydrate, mount } from "svelte";
import { Story, propsOf } from "./svelte.js";

export const show = async (root, story, context, complete) => {
  (complete ? hydrate : mount)(Story, { target: root, props: propsOf(story, context) });
  flushSync();
};
