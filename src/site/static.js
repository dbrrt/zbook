// Starts the worker that answers what a static host cannot.
{
  const script = document.currentScript;
  const needed = location.search !== "";
  if ("serviceWorker" in navigator) {
    navigator.serviceWorker.register(new URL("../worker.js", script.src)).then(async () => {
      if (navigator.serviceWorker.controller) return;
      await new Promise((ready) => navigator.serviceWorker.addEventListener("controllerchange", ready, { once: true }));
      document.documentElement.dataset.ready = "";
      // This page came from the host, which does not know about the part after the question mark.
      if (needed) location.reload();
    });
  }
  if (navigator.serviceWorker?.controller) document.documentElement.dataset.ready = "";
}
