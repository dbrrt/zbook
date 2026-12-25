import { render as write } from "svelte/server";
import { Story, propsOf } from "./svelte.js";

export const render = async (story, context) => {
  const { body, head } = await write(Story, { props: propsOf(story, context) });
  return { html: body, head };
};
