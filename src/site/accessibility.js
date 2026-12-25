// Looks for mistakes that keep people from using a story. A machine finds some of them, never all.
{
  const { role, name, all, describe, isHidden } = window.zbookRoles;

  const fields = /^(textbox|searchbox|combobox|listbox|checkbox|radio|switch|slider|spinbutton)$/;
  const roles = new Set(("alert alertdialog application article banner blockquote button caption cell checkbox code columnheader combobox complementary contentinfo definition deletion dialog directory document emphasis feed figure form generic grid gridcell group heading img image insertion link list listbox listitem log main marquee math menu menubar menuitem menuitemcheckbox menuitemradio meter navigation none note option paragraph presentation progressbar radio radiogroup region row rowgroup rowheader scrollbar search searchbox separator slider spinbutton status strong subscript superscript switch tab table tablist tabpanel term textbox time timer toolbar tooltip tree treegrid treeitem").split(" "));
  const attributes = new Set(("activedescendant atomic autocomplete braillelabel brailleroledescription busy checked colcount colindex colindextext colspan controls current describedby description details disabled dropeffect errormessage expanded flowto grabbed haspopup hidden invalid keyshortcuts label labelledby level live modal multiline multiselectable orientation owns placeholder posinset pressed readonly relevant required roledescription rowcount rowindex rowindextext rowspan selected setsize sort valuemax valuemin valuenow valuetext").split(" ").map((word) => "aria-" + word));
  const references = ["aria-labelledby", "aria-describedby", "aria-controls", "aria-owns", "aria-activedescendant", "aria-details", "aria-errormessage", "aria-flowto"];
  const states = { checkbox: "aria-checked", switch: "aria-checked", radio: "aria-checked", menuitemcheckbox: "aria-checked", menuitemradio: "aria-checked", slider: "aria-valuenow", scrollbar: "aria-valuenow", combobox: "aria-expanded", heading: "aria-level" };

  const isDisabled = (element) => element.matches(":disabled") || element.closest("[aria-disabled=true]") !== null;
  const isNative = (element) => element.matches("a[href], area[href], button, input:not([type=hidden]), select, textarea, summary, iframe, audio[controls], video[controls], [contenteditable]:not([contenteditable=false])");
  const isFocusable = (element) => !element.matches(":disabled") && (isNative(element) || element.hasAttribute("tabindex"));
  const parentOf = (element) => element.assignedSlot ?? element.parentElement ?? element.getRootNode().host;

  const pen = new OffscreenCanvas(1, 1).getContext("2d", { willReadFrequently: true });
  const known = new Map();
  const color = (text) => {
    if (!known.has(text)) {
      pen.clearRect(0, 0, 1, 1);
      pen.fillStyle = text;
      pen.fillRect(0, 0, 1, 1);
      const [r, g, b, a] = pen.getImageData(0, 0, 1, 1).data;
      known.set(text, [r, g, b, a / 255]);
    }
    return known.get(text);
  };
  const over = ([r, g, b, a], [x, y, z]) => [r * a + x * (1 - a), g * a + y * (1 - a), b * a + z * (1 - a), 1];
  const luminance = ([r, g, b]) => {
    const [x, y, z] = [r, g, b].map((c) => ((c /= 255) <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4));
    return 0.2126 * x + 0.7152 * y + 0.0722 * z;
  };
  const contrast = (a, b) => {
    const [light, dark] = [luminance(a), luminance(b)].sort((x, y) => y - x);
    return (light + 0.05) / (dark + 0.05);
  };
  const hex = (c) => "#" + c.slice(0, 3).map((n) => Math.round(n).toString(16).padStart(2, "0")).join("");
  // The colors of an element's text and of what is behind it. Null when that is an image, and when the text
  // is there for screen readers only.
  const colors = (element) => {
    const layers = [];
    let opacity = 1;
    for (let at = element; at; at = parentOf(at)) {
      const style = getComputedStyle(at);
      opacity *= Number(style.opacity);
      const solid = layers.length && layers.at(-1)[3] === 1;
      if (solid) continue;
      if (style.backgroundImage !== "none") return null;
      const layer = color(style.backgroundColor);
      if (layer[3] > 0) layers.push(layer);
    }
    if (opacity === 0) return null;
    const isDark = getComputedStyle(document.documentElement).colorScheme.includes("dark") && matchMedia("(prefers-color-scheme: dark)").matches;
    const back = layers.reduceRight((below, layer) => over(layer, below), isDark ? [18, 18, 18, 1] : [255, 255, 255, 1]);
    const [r, g, b, a] = color(getComputedStyle(element).color);
    return { front: over([r, g, b, a * opacity], back), back };
  };

  const rules = {
    name(element, kind) {
      if (element.localName === "img" || element.localName === "area") return;
      const needs = /^(button|link|dialog|alertdialog|menuitem|tab|option|img|meter|progressbar)$/.test(kind) || fields.test(kind) || element.matches("input[type=password], input[type=file], input[type=color], input[type^=date], input[type=time], input[type=month], input[type=week], iframe, summary");
      // An option without text is how a select offers no choice.
      if (needs && !name(element) && element.localName !== "option") return "has no name. Give it text, a label, or aria-label";
    },
    alt(element) {
      if (element.matches("img:not([alt]):not([role=none]):not([role=presentation]), area[href]:not([alt])") && !name(element)) return 'has no alt. Describe the image, or use alt="" when it says nothing new';
    },
    role(element) {
      const own = element.getAttribute("role")?.trim().split(/\s+/) ?? [];
      if (own[0] && !own.some((word) => roles.has(word) || word.startsWith("doc-") || word.startsWith("graphics-"))) return `has the role "${own.join(" ")}", which does not exist`;
    },
    aria(element, kind) {
      for (const { name: attribute, value } of element.attributes) {
        if (!attribute.startsWith("aria-")) continue;
        if (!attributes.has(attribute)) return `has ${attribute}, which does not exist`;
        // A control may refer to what it has not opened yet.
        if (!references.includes(attribute) || element.ariaExpanded === "false") continue;
        for (const id of value.split(/\s+/)) if (id && !element.getRootNode().getElementById(id)) return `has ${attribute}="${id}", but there is no element with that id`;
      }
      const state = element.hasAttribute("role") && !isNative(element) && !/^h[1-6]$/.test(element.localName) && states[kind];
      if (state && !element.hasAttribute(state)) return `has the role "${kind}" but no ${state}`;
    },
    focus(element, kind) {
      if (element.tabIndex > 0 && element.hasAttribute("tabindex")) return "has a tabindex above 0, which puts it before everything else";
      if (element.hasAttribute("role") && /^(button|link|checkbox|switch|textbox|searchbox|combobox|slider|spinbutton)$/.test(kind) && !isFocusable(element) && !isDisabled(element)) return `has the role "${kind}" but cannot be reached with the keyboard. Add tabindex="0"`;
    },
    nested(element) {
      const isControl = (one) => one.matches("a[href], button, input:not([type=hidden]), select, textarea, [role=button], [role=link], [role=checkbox], [role=switch]");
      if (!isControl(element)) return;
      for (let at = parentOf(element); at; at = parentOf(at)) if (isControl(at)) return `is inside ${describe(at)}. A control cannot hold another`;
    },
    heading(element, kind, seen) {
      if (kind !== "heading") return;
      if (!name(element)) return "is an empty heading";
      const level = Number(element.ariaLevel ?? element.localName.slice(1));
      const before = seen.level;
      seen.level = level;
      if (before && level > before + 1) return `is a heading of level ${level} right after one of level ${before}`;
    },
    list(element) {
      if (element.localName === "li" && !element.hasAttribute("role") && !element.parentElement?.closest("ul, ol, menu, [role=list]")) return "is not in a list";
    },
    id(element, _, seen) {
      if (!element.id) return;
      const root = element.getRootNode();
      const ids = seen.ids.get(root) ?? seen.ids.set(root, new Set()).get(root);
      const isUsed = () => [...root.querySelectorAll("[for], [aria-labelledby], [aria-describedby], [aria-controls], [aria-owns]")].some((other) => ["for", ...references].some((attribute) => (other.getAttribute(attribute) ?? "").split(/\s+/).includes(element.id)));
      if (ids.has(element.id) && isUsed()) return "has the id of an earlier element, so what refers to it finds the other one";
      ids.add(element.id);
    },
    contrast(element) {
      const text = [...element.childNodes].some((node) => node instanceof Text && node.data.trim()) || (element.matches("input:not([type=checkbox], [type=radio], [type=range], [type=color], [type=file]), textarea, select") && element.value);
      const { width, height } = element.getBoundingClientRect();
      if (!text || width <= 1 || height <= 1 || isDisabled(element) || [...document.querySelectorAll(":disabled")].some((field) => [...(field.labels ?? [])].some((label) => label.contains(element)))) return;
      const found = colors(element);
      if (!found) return;
      const { fontSize, fontWeight } = getComputedStyle(element);
      const size = parseFloat(fontSize);
      const needed = size >= 24 || (size >= 18.66 && Number(fontWeight) >= 700) ? 3 : 4.5;
      const ratio = contrast(found.front, found.back);
      if (ratio < needed) return `has a contrast of ${(Math.floor(ratio * 100) / 100).toFixed(2)} (${hex(found.front)} on ${hex(found.back)}). It needs ${needed}`;
    },
    hidden(element) {
      if (element.ariaHidden !== "true") return;
      // An open dialog hides the page behind it and keeps the keyboard inside, often with guards that nobody hears.
      const isOpen = (dialog) => dialog.checkVisibility({ visibilityProperty: true }) && !dialog.closest("[aria-hidden=true]");
      if ([...document.querySelectorAll("dialog[open], [role=dialog], [role=alertdialog]")].some(isOpen)) return;
      const inside = [element, ...element.querySelectorAll("*")].find((one) => isFocusable(one) && one.tabIndex >= 0 && one.checkVisibility({ visibilityProperty: true }));
      if (inside) return `is hidden from screen readers, but the keyboard reaches ${inside === element ? "it" : describe(inside)}`;
    },
  };

  window.zbookAccessibility = (ignored = []) => {
    const problems = [];
    const seen = { level: 0, ids: new Map() };
    for (const element of all()) {
      if (!element.checkVisibility({ visibilityProperty: true })) continue;
      const muted = isHidden(element) || element.closest("[aria-hidden=true]");
      const kind = role(element);
      for (const [rule, check] of Object.entries(rules)) {
        if (ignored.includes(rule) || (muted && !["hidden", "contrast"].includes(rule))) continue;
        const message = check(element, kind, seen);
        if (message) problems.push({ rule, message: `${describe(element)} ${message}.` });
      }
    }
    return problems;
  };
}
