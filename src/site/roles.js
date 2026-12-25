// What assistive technology calls the elements of a page: their role and their name. A small part of the
// ARIA specifications, enough for finding elements the way people do.
{
  const inputs = { button: "button", submit: "button", reset: "button", image: "button", checkbox: "checkbox", radio: "radio", range: "slider", number: "spinbutton", search: "searchbox", text: "textbox", email: "textbox", tel: "textbox", url: "textbox" };
  const tags = {
    button: "button", textarea: "textbox", h1: "heading", h2: "heading", h3: "heading", h4: "heading", h5: "heading", h6: "heading",
    ul: "list", ol: "list", menu: "list", li: "listitem", nav: "navigation", main: "main", aside: "complementary", article: "article",
    table: "table", tr: "row", td: "cell", thead: "rowgroup", tbody: "rowgroup", tfoot: "rowgroup", dialog: "dialog", fieldset: "group", details: "group",
    option: "option", optgroup: "group", progress: "progressbar", meter: "meter", output: "status", hr: "separator", p: "paragraph", search: "search",
  };
  const from_content = new Set("button cell checkbox columnheader gridcell heading link menuitem menuitemcheckbox menuitemradio option radio row rowheader switch tab tooltip treeitem".split(" "));
  const tidy = (text) => text.replace(/\s+/g, " ").trim();

  const role = (element) => {
    const own = element.getAttribute("role")?.trim().split(/\s+/)[0];
    if (own) return own;
    const tag = element.localName;
    if (tag === "a" || tag === "area") return element.hasAttribute("href") ? "link" : "";
    if (tag === "input") return element.hasAttribute("list") && inputs[element.type] === "textbox" ? "combobox" : inputs[element.type] ?? "";
    if (tag === "select") return element.multiple || element.size > 1 ? "listbox" : "combobox";
    if (tag === "img") return element.getAttribute("alt") === "" ? "presentation" : "img";
    if (tag === "th") return element.scope === "row" ? "rowheader" : "columnheader";
    if (tag === "section") return name(element) ? "region" : "";
    if (tag === "form") return name(element) ? "form" : "";
    if (tag === "header" || tag === "footer") return element.closest("article, aside, main, nav, section") ? "" : tag === "header" ? "banner" : "contentinfo";
    return tags[tag] ?? "";
  };

  const isHidden = (element) => element.ariaHidden === "true" || !element.checkVisibility({ visibilityProperty: true });

  // The words in an element, with those that stand for its images and controls.
  const content = (element) => {
    let text = "";
    for (const node of element.localName === "slot" && element.assignedNodes().length ? element.assignedNodes() : (element.shadowRoot ?? element).childNodes) {
      if (node instanceof Text) text += node.data;
      else if (node instanceof Element && !isHidden(node)) {
        const inline = getComputedStyle(node).display.startsWith("inline");
        const part = node.getAttribute("aria-label") ?? (node.localName === "img" ? node.alt : content(node));
        text += inline ? part : ` ${part} `;
      }
    }
    return text;
  };

  const name = (element) => {
    const root = element.getRootNode();
    const others = (element.getAttribute("aria-labelledby") ?? "").split(/\s+/).map((id) => id && root.getElementById(id)).filter(Boolean);
    if (others.length) return tidy(others.map((other) => other.getAttribute("aria-label") ?? content(other)).join(" "));
    const label = tidy(element.getAttribute("aria-label") ?? "");
    if (label) return label;
    const tag = element.localName;
    let found = "";
    if (element.labels?.length) found = [...element.labels].map(content).join(" ");
    else if (tag === "input" && ["button", "submit", "reset"].includes(element.type)) found = element.value || { submit: "Submit", reset: "Reset" }[element.type] || "";
    else if (tag === "img" || tag === "area" || element.type === "image") found = element.getAttribute("alt") ?? "";
    else {
      const caption = { fieldset: "legend", table: "caption", figure: "figcaption" }[tag];
      const inner = caption && element.querySelector(`:scope > ${caption}`);
      if (inner) found = content(inner);
      else if (tag === "summary" || (!["section", "form"].includes(tag) && from_content.has(role(element)))) found = content(element);
    }
    return tidy(found) || tidy(element.getAttribute("title") ?? "") || tidy(element.getAttribute("placeholder") ?? "");
  };

  // Every element of the story, also in open shadow roots.
  const all = (root = document.body) => {
    const found = [];
    for (const element of root.querySelectorAll("*")) {
      if (element.localName === "zbook-notice") continue;
      found.push(element);
      if (element.shadowRoot) found.push(...all(element.shadowRoot));
    }
    return found;
  };

  const describe = (element) => {
    const known = name(element);
    return element.localName + (element.id ? "#" + element.id : "") + (known ? ` "${known.slice(0, 60)}"` : "");
  };

  window.zbookRoles = { role, name, all, describe, tidy, isHidden };
}
