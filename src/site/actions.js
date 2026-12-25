// Tells the page around the preview about chosen events, in the order they happen.
{
  const chosen = document.currentScript.dataset.events.split(" ");
  const describe = (element) => {
    if (!(element instanceof Element)) return element === window ? "window" : "document";
    const id = element.id ? "#" + element.id : "";
    const label = element.getAttribute("aria-label") ?? (element.childElementCount ? "" : element.textContent.trim().slice(0, 40));
    return element.localName + id + (label ? ` "${label}"` : "");
  };
  const value = (field) => (field.type === "password" ? "(hidden)" : field.value);
  const data = (event) => {
    const { target } = event;
    if (event instanceof SubmitEvent) {
      const entries = {};
      for (const [name, entry] of new FormData(target, event.submitter)) {
        const text = target.elements[name]?.type === "password" ? "(hidden)" : typeof entry === "string" ? entry : `file ${entry.name}`;
        entries[name] = name in entries ? [entries[name], text].flat() : text;
      }
      return entries;
    }
    if (event instanceof KeyboardEvent) return target.type === "password" ? "(hidden)" : event.key;
    if (event instanceof CustomEvent) return event.detail;
    if (event.type === "click") return undefined;
    if (target.matches?.("[type=checkbox], [type=radio]")) return target.checked;
    return target.matches?.("input, textarea, select") ? value(target) : undefined;
  };
  for (const type of chosen) {
    addEventListener(type, (event) => {
      let text;
      try { text = JSON.stringify(data(event)); } catch { text = "(cannot be shown)"; }
      parent.postMessage({ zbook: "action", type, target: describe(event.composedPath()[0]), data: text?.slice(0, 2000) }, location.origin);
    }, { capture: true });
  }
  // Sending the form would replace the story with a page that does not exist.
  if (chosen.includes("submit")) addEventListener("submit", (event) => event.preventDefault());
}
