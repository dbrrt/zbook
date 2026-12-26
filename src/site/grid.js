// Makes the frames of a grid as high as their stories, and scrolls them together.
{
  const frames = document.querySelectorAll(".grid iframe");
  let leading;
  const ready = (frame) => {
    const { contentWindow: view, contentDocument: inside } = frame;
    if (!inside?.documentElement || view.location.href === "about:blank") return;
    const fit = () => {
      // Its body, as the page itself is never smaller than its frame.
      const { height, top } = inside.body.getBoundingClientRect();
      const below = parseFloat(view.getComputedStyle(inside.body).marginBottom) || 0;
      frame.height = Math.min(700, Math.max(80, Math.ceil(height + top + view.scrollY + below)));
    };
    // A page that fills its frame would keep any height, so begin with the smallest.
    frame.height = 80;
    fit();
    new ResizeObserver(fit).observe(inside.body);
    for (const event of ["pointerenter", "wheel", "touchstart", "keydown", "focus"]) view.addEventListener(event, () => (leading = view), { passive: true });
    view.addEventListener("scroll", () => {
      // The others answer with scroll events of their own.
      if (leading && leading !== view) return;
      for (const other of frames) if (other !== frame) other.contentWindow.scrollTo(view.scrollX, view.scrollY);
    }, { passive: true });
  };
  for (const frame of frames) {
    frame.addEventListener("load", () => ready(frame));
    if (frame.contentDocument?.readyState === "complete") ready(frame);
  }
  const form = document.querySelector(".vary");
  form.addEventListener("change", () => form.requestSubmit());
  form.querySelector("button").hidden = true;
}
