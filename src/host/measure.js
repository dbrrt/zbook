// Shows the size, padding, and margin of the element under the pointer.
{
  const host = document.createElement("zbook-measure");
  const root = host.attachShadow({ mode: "open" });
  const style = new CSSStyleSheet();
  style.replaceSync(`
    div { position: fixed; z-index: 2147483646; pointer-events: none; box-sizing: border-box; }
    .margin { background: #f9ab0055; }
    .box { background: #1a73e855; outline: 1px solid #1a73e8; }
    .label { padding: 2px 6px; border-radius: 4px; background: #202124; color: #fff; font: 12px/1.5 ui-monospace, monospace; white-space: pre; }`);
  root.adoptedStyleSheets = [style];
  const [margin, box, label] = ["margin", "box", "label"].map((name) => {
    const div = document.createElement("div");
    div.className = name;
    return root.appendChild(div);
  });
  const place = (div, top, left, width, height) =>
    Object.assign(div.style, { top: top + "px", left: left + "px", width: width + "px", height: height + "px" });

  document.addEventListener("pointermove", ({ target }) => {
    if (!(target instanceof Element) || target === host) return;
    if (!host.isConnected) document.documentElement.append(host);
    const css = getComputedStyle(target);
    const sides = (name) => ["Top", "Right", "Bottom", "Left"].map((side) => parseFloat(css[name + side]) || 0);
    const rect = target.getBoundingClientRect();
    // Undoes the page's zoom for the overlay. Rectangles are in zoomed pixels and computed styles are not.
    const zoom = parseFloat(getComputedStyle(document.documentElement).zoom) || 1;
    host.style.zoom = 1 / zoom;
    const { top, left, width, height } = rect;
    const margins = sides("margin");
    const out = margins.map((n) => n * zoom);
    place(margin, top - out[0], left - out[3], width + out[1] + out[3], height + out[0] + out[2]);
    place(box, top, left, width, height);
    const list = (numbers) => numbers.map((n) => Math.round(n * 100) / 100);
    label.textContent = `${target.localName}  ${list([width / zoom, height / zoom]).join(" × ")}\npadding ${list(sides("padding")).join(" ")}\nmargin  ${list(margins).join(" ")}`;
    const below = top + height + 4;
    label.style.top = Math.max(0, below + label.offsetHeight > innerHeight ? top - label.offsetHeight - 4 : below) + "px";
    label.style.left = Math.max(0, Math.min(left, innerWidth - label.offsetWidth)) + "px";
  });
  document.documentElement.addEventListener("pointerleave", () => host.remove());
}
