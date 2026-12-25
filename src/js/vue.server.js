import { createSSRApp } from "vue";
import { renderToString } from "vue/server-renderer";
import { componentOf } from "./vue.js";

export const render = async (story, context) => {
  const app = createSSRApp(componentOf(story, context));
  let failure;
  app.config.errorHandler = (error) => void (failure ??= error);
  const html = await renderToString(app);
  if (failure) throw failure;
  return { html };
};
