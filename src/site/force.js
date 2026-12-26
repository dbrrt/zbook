// Shows states that need a pointer or a keyboard, and holds animations at a point. Runs before the page's own
// scripts and styles take effect.
{
  const { state, motion } = document.currentScript.dataset;
  // What each state means in a style sheet. Holding a button down includes being over it.
  const pseudos = { hover: ["hover"], active: ["hover", "active"], focus: ["focus-visible", "focus-within", "focus"] }[state] ?? [];
  const forced = "[data-zbook-forced]";
  const pattern = new RegExp(`:(${pseudos.join("|")})(?![\\w-])`, "g");
  const reduced = motion === "reduced";

  if (reduced) {
    const real = window.matchMedia.bind(window);
    window.matchMedia = (query) => real(always(query));
  }
  const always = (query) => query.replace(/\(\s*prefers-reduced-motion\s*(:\s*reduce\s*)?\)/g, "(min-width: 0px)").replace(/\(\s*prefers-reduced-motion\s*:\s*no-preference\s*\)/g, "(max-width: 0px)");

  const seen = new WeakSet();
  const rewrite = (sheet) => {
    let rules;
    try {
      rules = sheet.cssRules;
    } catch {
      return; // Another website's.
    }
    for (const rule of rules) {
      if (seen.has(rule)) continue;
      seen.add(rule);
      if (pseudos.length && rule.selectorText) {
        const next = rule.selectorText.replace(pattern, (own) => `:is(${own}, ${forced})`);
        if (next !== rule.selectorText) rule.selectorText = next;
      }
      if (reduced && rule.media) {
        const next = always(rule.media.mediaText);
        if (next !== rule.media.mediaText) rule.media.mediaText = next;
      }
      if (rule.styleSheet) rewrite(rule.styleSheet);
      if (rule.cssRules) rewrite(rule);
    }
  };

  const controls = "button, input, select, textarea, fieldset, [tabindex], a[href], summary, [contenteditable]";
  const mark = () => {
    for (const sheet of [...document.styleSheets, ...document.adoptedStyleSheets]) rewrite(sheet);
    if (state === "disabled") for (const one of document.body.querySelectorAll("button, input, select, textarea, fieldset")) one.disabled || (one.disabled = true);
    else if (pseudos.length) for (const one of document.body.querySelectorAll(state === "focus" ? controls : "*")) if (!one.matches(":disabled") && !one.hasAttribute("data-zbook-forced")) one.setAttribute("data-zbook-forced", "");
  };

  const hold = () => {
    for (const animation of document.getAnimations()) {
      if (motion === "slow") animation.playbackRate = 0.1;
      else if (motion?.endsWith("%")) {
        const { delay, duration, iterations } = animation.effect.getComputedTiming();
        animation.pause();
        // One round stands for those that never end. The very end of an animation is no longer part of it.
        animation.currentTime = delay + Math.min(duration * (iterations === Infinity ? 1 : iterations) * (parseFloat(motion) / 100), duration * (iterations === Infinity ? 1 : iterations) - 0.01);
      }
    }
  };

  const start = () => {
    // Browsers draw their own ring around what has the focus, below every style of the page.
    if (state === "focus") {
      const ring = new CSSStyleSheet();
      ring.replaceSync(`@layer zbook { ${forced}:not(fieldset) { outline: -webkit-focus-ring-color auto 1px; } }`);
      document.adoptedStyleSheets = [ring, ...document.adoptedStyleSheets];
    }
    mark();
    hold();
    if (state) new MutationObserver(mark).observe(document.body, { childList: true, subtree: true });
  };
  document.addEventListener("DOMContentLoaded", start);
  addEventListener("load", () => (mark(), hold()));
  for (const event of ["animationstart", "transitionrun"]) document.addEventListener(event, hold, true);
}
