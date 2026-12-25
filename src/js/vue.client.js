import { createApp, createSSRApp, nextTick } from "vue";
import { componentOf } from "./vue.js";

export const show = async (root, story, context, complete) => {
  const app = (complete ? createSSRApp : createApp)(componentOf(story, context));
  const { warnHandler } = app.config;
  // Vue only warns when the HTML is not what it expected.
  app.config.warnHandler = (message, ...rest) => (/hydration/i.test(message) ? reportError(new Error(message)) : warnHandler ? warnHandler(message, ...rest) : console.warn(message));
  app.mount(root);
  await nextTick();
};
