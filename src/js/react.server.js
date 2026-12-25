import * as server from "react-dom/server";
import { elementOf } from "./react.js";

/** Waits for what the story suspends on, so that the HTML is complete. */
export const render = async (story, context) => {
  const element = elementOf(story, context);
  if (!server.renderToPipeableStream) return { html: server.renderToString(element) };
  const { Writable } = await import("node:stream");
  const chunks = [];
  await new Promise((done, failed) => {
    let failure;
    const { pipe } = server.renderToPipeableStream(element, {
      onError: (error) => void (failure ??= error),
      onShellError: failed,
      onAllReady() {
        if (failure) return failed(failure);
        pipe(new Writable({
          write(chunk, _, next) {
            chunks.push(chunk);
            next();
          },
          final(next) {
            next();
            done();
          },
        }));
      },
    });
  });
  return { html: Buffer.concat(chunks).toString() };
};
